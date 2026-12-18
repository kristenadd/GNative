import Foundation

/// What changed after a sync step, so the UI reloads only what it must.
struct SyncChange: Sendable {
    var labelsChanged = false
    var messagesChanged = false
    var newInboxMessages: [MessageSummary] = []
}

/// Keeps one account's `MailStore` in step with Gmail using the History API.
/// All writes are optimistic: the store is updated first, then the server,
/// and rolled back if the server rejects the change.
actor SyncEngine {
    let accountID: String
    let api: GmailAPI
    let store: MailStore

    private var onChange: (@Sendable (SyncChange) async -> Void)?
    private var incrementalRunning = false
    private var incrementalPending = false
    /// Labels whose counts changed and will be re-read together after a short pause.
    private var pendingCountLabels = Set<String>()
    private var countRefreshTask: Task<Void, Never>?

    /// Demo/offline mode: changes stay local and nothing talks to Google.
    private(set) var offline = false
    func setOffline(_ value: Bool) { offline = value }

    static let pageSize = 100

    init(accountID: String, api: GmailAPI, store: MailStore, offline: Bool = false) {
        self.offline = offline
        self.accountID = accountID
        self.api = api
        self.store = store
    }

    func setOnChange(_ handler: @escaping @Sendable (SyncChange) async -> Void) {
        onChange = handler
    }

    private func notify(_ change: SyncChange) async {
        await onChange?(change)
    }

    // MARK: Bootstrap & labels

    /// First run: remember the history position before fetching anything so no change is missed.
    func bootstrapIfNeeded() async throws {
        if offline { return }
        if await store.value("historyId") == nil {
            let profile = try await api.profile()
            await store.setValue(profile.historyId, for: "historyId")
        }
        try await refreshLabels(force: true)
    }

    /// Re-reads the label list (1 quota unit). Message counts need one request per label, so
    /// `force` re-reads every label's counts (only at launch); otherwise only labels that have
    /// none yet, such as one just created, are read.
    func refreshLabels(force: Bool = false) async throws {
        if offline {
            await store.saveLabels(await store.labelsWithLocalCounts())
            await notify(SyncChange(labelsChanged: true))
            return
        }
        let basic = try await api.labels()
        let old = await store.labels()
        let oldByID = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let countable = basic.filter { Self.hasCounts($0.id) }
        let needCounts = force ? countable.map(\.id) : countable.filter { oldByID[$0.id]?.messagesTotal == nil }.map(\.id)
        let detailed = needCounts.isEmpty ? [] : try await api.labelsWithCounts(ids: needCounts)
        let byID = Dictionary(detailed.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let merged = basic.map { label -> GLabel in
            if let fresh = byID[label.id] { return fresh }
            var l = label
            if let prior = oldByID[label.id] {
                l.messagesTotal = prior.messagesTotal
                l.messagesUnread = prior.messagesUnread
                l.threadsTotal = prior.threadsTotal
                l.threadsUnread = prior.threadsUnread
            }
            return l
        }
        if Set(old) != Set(merged) {
            await store.saveLabels(merged)
            await notify(SyncChange(labelsChanged: true))
        }
    }

    private static func hasCounts(_ id: String) -> Bool {
        !id.hasPrefix("CATEGORY_") && id != "CHAT" && id != MailboxID.allMail
    }

    /// Queues a count refresh for just these labels. Changes within ~1.5 s share one batch request,
    /// which costs 1 quota unit per label instead of re-reading all of them.
    func scheduleCountRefresh(_ ids: Set<String>) {
        let ids = ids.filter(Self.hasCounts)
        guard !offline, !ids.isEmpty else { return }
        pendingCountLabels.formUnion(ids)
        guard countRefreshTask == nil else { return }
        countRefreshTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await self.flushCountRefresh()
        }
    }

    private func flushCountRefresh() async {
        let ids = pendingCountLabels
        pendingCountLabels = []
        countRefreshTask = nil
        guard !ids.isEmpty else { return }
        let old = await store.labels()
        let known = Set(old.map(\.id))
        if !ids.isSubset(of: known) {
            // A label we haven't seen (made in Gmail on the web, or by a filter): re-read the list too.
            try? await refreshLabels()
        }
        guard let fresh = try? await api.labelsWithCounts(ids: Array(ids)), !fresh.isEmpty else { return }
        let byID = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let current = await store.labels()
        let merged = current.map { byID[$0.id] ?? $0 }
        if merged != current {
            await store.saveLabels(merged)
            await notify(SyncChange(labelsChanged: true))
        }
    }

    /// Labels whose counts a change can affect: the labels added or removed, and when read state
    /// changes, every label the messages carry (each label has its own unread count).
    static func affectedLabels(add: some Sequence<String>, remove: some Sequence<String>,
                                       messageLabels: [Set<String>]) -> Set<String> {
        var out = Set(add).union(remove)
        if out.contains("UNREAD") || out.contains("TRASH") || out.contains("SPAM") {
            for labels in messageLabels { out.formUnion(labels) }
        }
        out.remove("UNREAD")
        return out
    }

    // MARK: Mailbox pages

    /// Fetches the newest page of a mailbox and reconciles it with the cache.
    func syncHead(mailbox label: String) async throws {
        if offline { return }
        let list = try await api.listMessages(labelId: label, pageToken: nil, maxResults: Self.pageSize)
        let refs = list.messages ?? []
        if await store.value("page:\(label)") == nil {
            await store.setValue(list.nextPageToken ?? "", for: "page:\(label)")
        }
        var changed = try await ingest(ids: refs.map(\.id), expectLabel: label)

        // Anything cached in this window that the server no longer lists in this
        // mailbox has moved; refresh just those.
        if let newest = try? await fetchedDates(refs), !refs.isEmpty {
            let cached = await store.ids(inMailbox: label, from: newest.oldest, to: .distantFuture)
            let listed = Set(refs.map(\.id))
            let stale = cached.filter { !listed.contains($0) }
            if !stale.isEmpty {
                try await refreshLabelsOf(ids: stale)
                changed = true
            }
        }
        if changed { await notify(SyncChange(messagesChanged: true)) }
    }

    private func fetchedDates(_ refs: [GMessageRef]) async throws -> (oldest: Date, newest: Date) {
        let cached = await store.messages(ids: refs.map(\.id))
        let dates = cached.map(\.date)
        guard let min = dates.min(), let max = dates.max() else { throw CancellationError() }
        return (min, max)
    }

    /// Loads the next older page. Returns false when the mailbox is exhausted.
    @discardableResult
    func loadMore(mailbox label: String) async throws -> Bool {
        if offline { return false }
        let token = await store.value("page:\(label)")
        if token == "" { return false }
        if token == nil {
            try await syncHead(mailbox: label)
            return await store.value("page:\(label)") != ""
        }
        let list = try await api.listMessages(labelId: label, pageToken: token, maxResults: Self.pageSize)
        await store.setValue(list.nextPageToken ?? "", for: "page:\(label)")
        if try await ingest(ids: (list.messages ?? []).map(\.id), expectLabel: label) {
            await notify(SyncChange(messagesChanged: true))
        }
        return list.nextPageToken != nil
    }

    /// Fetches metadata for unknown IDs and fixes label sets of known ones.
    private func ingest(ids: [String], expectLabel: String?) async throws -> Bool {
        guard !ids.isEmpty else { return false }
        let known = await store.labelSets(ids: ids)
        let unknown = ids.filter { known[$0] == nil }
        var changed = false
        if !unknown.isEmpty {
            let (msgs, _) = try await api.batchGetMessages(ids: unknown, format: .metadata)
            await store.upsert(msgs.map { MessageSummary.from($0, accountID: accountID) })
            changed = !msgs.isEmpty
        }
        if let label = expectLabel, label != MailboxID.allMail {
            let wrong = known.filter { !$0.value.contains(label) }.map(\.key)
            if !wrong.isEmpty {
                try await refreshLabelsOf(ids: wrong)
                changed = true
            }
        }
        return changed
    }

    private func refreshLabelsOf(ids: [String]) async throws {
        let (msgs, missing) = try await api.batchGetMessages(ids: ids, format: .minimal)
        var updates: [String: Set<String>] = [:]
        for m in msgs { updates[m.id] = Set(m.labelIds ?? []) }
        await store.setLabels(updates)
        await store.delete(ids: missing)
    }

    // MARK: Search

    /// Runs a Gmail search and makes sure every hit is cached. Returns IDs in server order.
    func search(query: String, mailbox: String?) async throws -> [String] {
        if offline { return await store.searchLocal(query, label: mailbox).map(\.messageID) }
        let list = try await api.listMessages(labelId: mailbox, query: query, maxResults: 150)
        let ids = (list.messages ?? []).map(\.id)
        _ = try await ingest(ids: ids, expectLabel: nil)
        return ids
    }

    // MARK: Incremental (History API)

    func incrementalSync() async throws {
        if incrementalRunning { incrementalPending = true; return }
        incrementalRunning = true
        defer { incrementalRunning = false }
        repeat {
            incrementalPending = false
            try await runIncremental()
        } while incrementalPending
    }

    private func runIncremental() async throws {
        if offline { return }
        guard let start = await store.value("historyId") else {
            try await bootstrapIfNeeded()
            return
        }
        var pageToken: String?
        var latest = start
        var added = Set<String>()
        var touched = Set<String>()
        var deleted = Set<String>()
        var labelDeltas: [String: (add: Set<String>, remove: Set<String>)] = [:]

        repeat {
            let page: GHistoryList
            do {
                page = try await api.history(startHistoryId: start, pageToken: pageToken)
            } catch let e as APIError where e.status == 404 {
                // History expired (offline too long): start over from the current position.
                try await resetHistory()
                return
            }
            for h in page.history ?? [] {
                for a in h.messagesAdded ?? [] { added.insert(a.message.id); touched.insert(a.message.id); deleted.remove(a.message.id) }
                for d in h.messagesDeleted ?? [] { deleted.insert(d.message.id) }
                for c in h.labelsAdded ?? [] {
                    touched.insert(c.message.id)
                    labelDeltas[c.message.id, default: ([], [])].add.formUnion(c.labelIds ?? [])
                    labelDeltas[c.message.id]!.remove.subtract(c.labelIds ?? [])
                }
                for c in h.labelsRemoved ?? [] {
                    touched.insert(c.message.id)
                    labelDeltas[c.message.id, default: ([], [])].remove.formUnion(c.labelIds ?? [])
                    labelDeltas[c.message.id]!.add.subtract(c.labelIds ?? [])
                }
            }
            if let h = page.historyId { latest = h }
            pageToken = page.nextPageToken
        } while pageToken != nil

        touched.subtract(deleted)
        var affected = Set<String>()
        if !deleted.isEmpty {
            for labels in await store.labelSets(ids: Array(deleted)).values { affected.formUnion(labels) }
            await store.delete(ids: Array(deleted))
        }

        let known = await store.labelSets(ids: Array(touched))
        let unknown = touched.filter { known[$0] == nil }

        // Label-only changes to cached messages are applied locally from the
        // history deltas: no extra requests.
        var updates: [String: Set<String>] = [:]
        for (id, labels) in known {
            guard let delta = labelDeltas[id], !added.contains(id) else { continue }
            updates[id] = labels.union(delta.add).subtracting(delta.remove)
            affected.formUnion(Self.affectedLabels(add: delta.add, remove: delta.remove, messageLabels: [labels]))
        }
        if !updates.isEmpty { await store.setLabels(updates) }

        var newInbox: [MessageSummary] = []
        if !unknown.isEmpty {
            let (msgs, missing) = try await api.batchGetMessages(ids: Array(unknown), format: .metadata)
            let summaries = msgs.map { MessageSummary.from($0, accountID: accountID) }
            for m in summaries { affected.formUnion(m.labelIDs) }
            await store.upsert(summaries)
            await store.delete(ids: missing)
            newInbox = summaries.filter { added.contains($0.messageID) && $0.labelIDs.contains("INBOX") && $0.isUnread }
        }
        await store.setValue(latest, for: "historyId")

        let changed = !touched.isEmpty || !deleted.isEmpty
        if changed {
            scheduleCountRefresh(affected)
            await notify(SyncChange(messagesChanged: true, newInboxMessages: newInbox))
        }
    }

    private func resetHistory() async throws {
        let profile = try await api.profile()
        await store.setValue(profile.historyId, for: "historyId")
        for key in ["INBOX", MailboxID.allMail] { try? await syncHead(mailbox: key) }
        try? await refreshLabels(force: true)
        await notify(SyncChange(labelsChanged: true, messagesChanged: true))
    }

    // MARK: Mutations

    /// Optimistically changes labels, then commits to Gmail. Rolls back on failure.
    func modify(ids: [String], add: [String], remove: [String]) async throws {
        guard !ids.isEmpty, !(add.isEmpty && remove.isEmpty) else { return }
        let previous = await store.modify(ids: ids, add: add, remove: remove)
        await notify(SyncChange(messagesChanged: true))
        if offline { try? await refreshLabels(force: true); return }
        do {
            try await api.batchModify(ids: ids, add: add, remove: remove)
            scheduleCountRefresh(Self.affectedLabels(add: add, remove: remove, messageLabels: Array(previous.values)))
        } catch where error.isCancellation {
            // The request may already have reached Gmail, so a rollback could be wrong.
            // Keep the optimistic state and let the next history sync reconcile it.
            throw error
        } catch {
            await store.setLabels(previous)
            await notify(SyncChange(messagesChanged: true))
            throw error
        }
    }

    func deleteForever(ids: [String]) async throws {
        try await api.batchDelete(ids: ids)
        await store.delete(ids: ids)
        await notify(SyncChange(messagesChanged: true))
    }

    // MARK: Bodies

    func body(for id: String) async throws -> MessageBody {
        if let cached = await store.body(id) { return cached }
        if offline { return MessageBody(html: nil, text: "(Demo message)", attachments: [], headers: []) }
        let full = try await api.message(id: id, format: .full)
        var body = MessageParser.parse(full)
        body = try await resolveInlineImages(body, messageID: id)
        await store.saveBody(body, id: id)
        // Full fetch also has fresh labels.
        if let labels = full.labelIds { await store.setLabels([id: Set(labels)]) }
        return body
    }

    /// Replaces cid: references with data: URLs so WebKit can render inline images offline.
    private func resolveInlineImages(_ body: MessageBody, messageID: String) async throws -> MessageBody {
        guard var html = body.html else { return body }
        for a in body.attachments {
            guard let cid = a.contentId, html.contains("cid:\(cid)") else { continue }
            var data: Data?
            if let inline = a.inlineData { data = Data(base64URLEncoded: inline) }
            else if let attID = a.attachmentId { data = try? await api.attachment(messageId: messageID, attachmentId: attID) }
            guard let data else { continue }
            html = html.replacingOccurrences(of: "cid:\(cid)", with: "data:\(a.mimeType);base64,\(data.base64EncodedString())")
        }
        var b = body
        b.html = html
        return b
    }

    /// Background prefetch of bodies so opening a message is instant.
    func prefetchBodies(ids: [String]) async {
        for id in ids {
            if Task.isCancelled { return }
            if await store.hasBody(id) { continue }
            _ = try? await body(for: id)
        }
    }

    func attachmentData(messageID: String, attachment: AttachmentInfo) async throws -> Data {
        if let inline = attachment.inlineData, let d = Data(base64URLEncoded: inline) { return d }
        guard let id = attachment.attachmentId else { return Data() }
        return try await api.attachment(messageId: messageID, attachmentId: id)
    }
}
