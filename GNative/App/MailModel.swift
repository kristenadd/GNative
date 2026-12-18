import AppKit
import Foundation
import Observation
import UserNotifications

enum SearchScope: String, CaseIterable, Identifiable {
    case allMailboxes = "All Mailboxes"
    case currentMailbox = "Current Mailbox"
    var id: String { rawValue }
}

@MainActor @Observable
final class MailModel {
    // Accounts
    var accounts: [Account] = []
    var isSigningIn = false
    var needsOAuthSetup: Bool { !OAuthConfig.isConfigured }

    // Navigation
    var selectedMailbox: MailboxRef? = .unifiedInbox {
        didSet { if oldValue != selectedMailbox { mailboxChanged() } }
    }
    var messages: [MessageSummary] = []
    var selection: Set<String> = [] {
        didSet { if oldValue != selection { selectionChanged() } }
    }

    // Search
    var searchText = ""
    var searchScope: SearchScope = .allMailboxes
    var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespaces).isEmpty }
    var searchInFlight = false

    // Status
    var isLoadingMore = false
    var canLoadMore = true
    var errorMessage: String?
    var activeSyncs = 0

    // Compose
    var drafts: [UUID: ComposeDraft] = [:]

    let push = PushManager()
    /// Google Contacts, for address autocomplete; set at launch.
    weak var contacts: ContactsModel?
    weak var calendar: CalendarModel?

    private var listLimit = 300
    private var prefetchTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var markReadTask: Task<Void, Never>?
    private var reloadScheduled = false

    let isDemo = ProcessInfo.processInfo.arguments.contains("-demo")

    init() {
        if isDemo {
            accounts = DemoData.makeAccounts()
            return
        }
        // Unit tests host inside the app: never load real accounts (or their Keychain items) then.
        if NSClassFromString("XCTestCase") != nil { return }
        for email in AccountList.load() {
            if let account = try? Account(email: email) { accounts.append(account) }
        }
        if accounts.count == 1 { selectedMailbox = MailboxRef(accountID: accounts[0].id, labelID: "INBOX") }
    }

    // MARK: Lifecycle

    private var startTask: Task<Void, Never>?
    private var activeObserver: NSObjectProtocol?

    /// Starts sync and push once for the life of the app. Not tied to a window: closing the
    /// main window must not cancel sync or restart push when it reopens.
    func startIfNeeded() {
        guard startTask == nil else { return }
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.syncAllIncremental() }
        }
        startTask = Task { await start() }
    }

    private func start() async {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        for account in accounts {
            if isDemo { await DemoData.populate(account) }
            await account.loadCachedLabels()
            wire(account)
        }
        await reloadList()
        if isDemo { return }
        push.attach(self)
        await withTaskGroup(of: Void.self) { group in
            for account in accounts { group.addTask { await self.initialSync(account) } }
        }
    }

    private func wire(_ account: Account) {
        let accountID = account.id
        Task {
            await account.engine.setOnChange { [weak self] change in
                await self?.handle(change, accountID: accountID)
            }
        }
    }

    private func initialSync(_ account: Account) async {
        await runSync(account) {
            try await account.engine.bootstrapIfNeeded()
            account.sendAs = (try? await account.api.sendAs()) ?? account.sendAs
            try await account.engine.incrementalSync()
            try await account.engine.syncHead(mailbox: "INBOX")
            if let current = self.selectedMailbox, current.accountID == account.id, current.labelID != "INBOX" {
                try await account.engine.syncHead(mailbox: current.labelID)
            }
        }
        prefetchVisibleBodies()
    }

    private func runSync(_ account: Account, _ work: @escaping () async throws -> Void) async {
        account.isSyncing = true
        activeSyncs += 1
        defer {
            account.isSyncing = false
            activeSyncs -= 1
        }
        do {
            try await work()
            account.lastError = nil
            account.needsReauth = false
            account.lastSync = Date()
        } catch AuthError.notSignedIn {
            account.needsReauth = true
            account.lastError = "Sign in again to continue syncing."
        } catch where error.isCancellation {
        } catch {
            account.lastError = error.localizedDescription
            GmailQuota.log.error("Sync failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func account(_ id: String?) -> Account? {
        guard let id else { return nil }
        return accounts.first { $0.id.lowercased() == id.lowercased() }
    }

    // MARK: Accounts

    func addAccount() async {
        guard OAuthConfig.isConfigured else { return }
        isSigningIn = true
        defer { isSigningIn = false }
        do {
            let auth = GoogleAuth(accountEmail: nil)
            try await auth.signIn()
            let probe = GmailAPI(client: GoogleClient(auth: auth))
            let profile = try await probe.profile()
            let email = profile.emailAddress.lowercased()
            await auth.bind(toEmail: email)
            if let existing = account(email) {
                existing.needsReauth = false
                await initialSync(existing)
                return
            }
            let account = try Account(email: email, auth: auth)
            accounts.append(account)
            AccountList.save(accounts.map(\.id))
            wire(account)
            if accounts.count == 1 { selectedMailbox = MailboxRef(accountID: email, labelID: "INBOX") }
            await push.accountAdded(account)
            await initialSync(account)
            await reloadList()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reauthenticate(_ account: Account) async {
        isSigningIn = true
        defer { isSigningIn = false }
        do {
            try await account.auth.signIn()
            account.needsReauth = false
            await initialSync(account)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func removeAccount(_ account: Account) async {
        try? await account.api.stopWatch()
        await account.auth.signOut()
        await account.store.wipe()
        try? FileManager.default.removeItem(at: MailStore.databaseURL(for: account.id))
        accounts.removeAll { $0.id == account.id }
        AccountList.save(accounts.map(\.id))
        contacts?.removeAccount(account.id)
        calendar?.refresh()
        if selectedMailbox?.accountID == account.id {
            selectedMailbox = accounts.first.map { MailboxRef(accountID: $0.id, labelID: "INBOX") } ?? .unifiedInbox
        }
        await reloadList()
    }

    func moveAccount(from: IndexSet, to: Int) {
        accounts.move(fromOffsets: from, toOffset: to)
        AccountList.save(accounts.map(\.id))
    }

    // MARK: Sync entry points

    func syncAllIncremental() async {
        await withTaskGroup(of: Void.self) { group in
            for account in accounts where !account.needsReauth {
                group.addTask { await self.runSync(account) { try await account.engine.incrementalSync() } }
            }
        }
    }

    func syncIncremental(email: String) async {
        guard let account = account(email) else { return }
        await runSync(account) { try await account.engine.incrementalSync() }
    }

    /// "Get Mail": history sync for every account plus a refresh of the visible mailbox.
    func getMail() async {
        await syncAllIncremental()
        guard let box = selectedMailbox else { return }
        for account in accountsFor(box) {
            await runSync(account) { try await account.engine.syncHead(mailbox: box.labelID) }
        }
    }

    private func handle(_ change: SyncChange, accountID: String) {
        guard let account = account(accountID) else { return }
        if change.labelsChanged || change.messagesChanged {
            Task {
                account.labels = await account.store.labels()
                account.rebuildTree()
                updateDockBadge()
            }
        }
        if change.messagesChanged { scheduleReload() }
        if !change.newInboxMessages.isEmpty { notify(change.newInboxMessages, account: account) }
    }

    /// Coalesces bursts of change notifications into one list reload.
    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        Task {
            try? await Task.sleep(nanoseconds: 30_000_000)
            reloadScheduled = false
            if isSearching { await refreshSearchFromCache() } else { await reloadList() }
        }
    }

    // MARK: Mailbox list

    func accountsFor(_ box: MailboxRef) -> [Account] {
        if let id = box.accountID { return account(id).map { [$0] } ?? [] }
        return accounts
    }

    private func mailboxChanged() {
        listLimit = 300
        canLoadMore = true
        selection = []
        searchText = ""
        Task {
            await reloadList()
            guard let box = selectedMailbox else { return }
            for account in accountsFor(box) {
                Task { await runSync(account) { try await account.engine.syncHead(mailbox: box.labelID) } }
            }
        }
    }

    func reloadList() async {
        guard let box = selectedMailbox else { messages = []; return }
        var merged: [MessageSummary] = []
        for account in accountsFor(box) {
            merged += await account.store.messages(inMailbox: box.labelID, limit: listLimit)
        }
        if box.isUnified { merged.sort { $0.date > $1.date } }
        if merged.count > listLimit { merged = Array(merged.prefix(listLimit)) }
        if merged != messages { messages = merged }
        // Drop selections that left this mailbox.
        let ids = Set(messages.map(\.id))
        let kept = selection.intersection(ids)
        if kept != selection { selection = kept }
    }

    func loadMore() async {
        guard !isLoadingMore, canLoadMore, !isSearching, let box = selectedMailbox else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        listLimit += 300
        var more = false
        for account in accountsFor(box) {
            let cached = await account.store.count(inMailbox: box.labelID)
            if cached < listLimit {
                more = (try? await account.engine.loadMore(mailbox: box.labelID)) ?? false || more
            } else {
                more = true
            }
        }
        canLoadMore = more
        await reloadList()
    }

    var selectedMessages: [MessageSummary] {
        messages.filter { selection.contains($0.id) }
    }

    var title: String {
        guard let box = selectedMailbox else { return "GNative" }
        if isSearching { return "Search" }
        let name = MailboxTreeBuilder.displayName(forLabelID: box.labelID)
            ?? account(box.accountID)?.displayName(forLabel: box.labelID) ?? box.labelID
        if box.isUnified { return box.labelID == "INBOX" ? "All Inboxes" : "All \(name)" }
        return name
    }

    var subtitle: String {
        guard let box = selectedMailbox else { return "" }
        let unread = accountsFor(box).compactMap { $0.label(box.labelID)?.messagesUnread }.reduce(0, +)
        let total = accountsFor(box).compactMap { $0.label(box.labelID)?.messagesTotal }.reduce(0, +)
        if isSearching { return "\(messages.count) results" }
        if box.labelID == "DRAFT" || box.labelID == "SENT" { return "\(total) messages" }
        return unread > 0 ? "\(total) messages, \(unread) unread" : "\(total) messages"
    }

    private func prefetchVisibleBodies() {
        prefetchTask?.cancel()
        let ids = messages.prefix(25).map(\.id)
        prefetchTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            var byAccount: [String: [String]] = [:]
            for key in ids { if let k = MessageKey.split(key) { byAccount[k.account, default: []].append(k.message) } }
            for (accountID, msgIDs) in byAccount {
                await self.account(accountID)?.engine.prefetchBodies(ids: msgIDs)
            }
        }
    }

    // MARK: Selection & read state

    private func selectionChanged() {
        markReadTask?.cancel()
        guard selection.count == 1, let key = selection.first,
              let msg = messages.first(where: { $0.id == key }), msg.isUnread else { return }
        let delay = UserDefaults.standard.object(forKey: "markReadDelay") as? Double ?? 0
        guard delay >= 0 else { return } // negative = never
        // Wait for the selection to settle so arrowing through the list doesn't fire a
        // request per message. Only this wait is cancellable: once the change starts it
        // runs in its own task, so moving on can't abort a request already sent to Gmail.
        let settle = max(delay, 0.25)
        markReadTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
            guard !Task.isCancelled, selection == [key] else { return }
            Task { await self.modify([key], add: [], remove: ["UNREAD"]) }
        }
    }

    func message(_ key: String) -> MessageSummary? {
        messages.first { $0.id == key }
    }

    func body(for key: String) async throws -> MessageBody {
        guard let k = MessageKey.split(key), let account = account(k.account) else { throw APIError.invalidResponse }
        return try await account.engine.body(for: k.message)
    }

    func cachedSummary(_ key: String) async -> MessageSummary? {
        if let m = message(key) { return m }
        guard let k = MessageKey.split(key), let account = account(k.account) else { return nil }
        return await account.store.messages(ids: [k.message]).first
    }

    // MARK: Mutations

    /// Groups message keys by account and applies the same label delta.
    func modify(_ keys: [String], add: [String], remove: [String]) async {
        var byAccount: [String: [String]] = [:]
        for key in keys { if let k = MessageKey.split(key) { byAccount[k.account, default: []].append(k.message) } }
        for (accountID, ids) in byAccount {
            guard let account = account(accountID) else { continue }
            do {
                try await account.engine.modify(ids: ids, add: add, remove: remove)
            } catch where error.isCancellation {
                // Not a failure: the next sync reconciles whatever Gmail applied.
            } catch {
                errorMessage = "Couldn’t update messages: \(error.localizedDescription)"
            }
        }
    }

    /// Keeps the selection on the next message after the current ones leave the list (like Mail).
    private func advanceSelection(removing keys: [String]) {
        guard let first = messages.firstIndex(where: { keys.contains($0.id) }) else { return }
        let remaining = messages.enumerated().filter { !keys.contains($0.element.id) }
        let next = remaining.first { $0.offset > first } ?? remaining.last
        selection = next.map { [$0.element.id] } ?? []
    }

    private func targets(_ keys: [String]?) -> [String] {
        keys ?? Array(selection)
    }

    func toggleRead(_ keys: [String]? = nil) {
        let keys = targets(keys)
        let anyUnread = keys.contains { message($0)?.isUnread ?? false }
        Task { await modify(keys, add: anyUnread ? [] : ["UNREAD"], remove: anyUnread ? ["UNREAD"] : []) }
    }

    func toggleStar(_ keys: [String]? = nil) {
        let keys = targets(keys)
        let allStarred = keys.allSatisfy { message($0)?.isStarred ?? false }
        Task { await modify(keys, add: allStarred ? [] : ["STARRED"], remove: allStarred ? ["STARRED"] : []) }
    }

    func archive(_ keys: [String]? = nil) {
        let keys = targets(keys)
        guard !keys.isEmpty else { return }
        let source = selectedMailbox?.labelID
        let change = MoveRules.change(from: source == MailboxID.allMail ? "INBOX" : source, to: MailboxID.allMail)
            ?? .init(add: [], remove: ["INBOX"])
        advanceSelection(removing: keys)
        Task { await modify(keys, add: change.add, remove: change.remove) }
    }

    func trash(_ keys: [String]? = nil) {
        let keys = targets(keys)
        guard !keys.isEmpty else { return }
        advanceSelection(removing: keys)
        if selectedMailbox?.labelID == "TRASH" {
            Task { await deleteForever(keys) }
        } else {
            Task { await modify(keys, add: ["TRASH"], remove: []) }
        }
    }

    func deleteForever(_ keys: [String]) async {
        var byAccount: [String: [String]] = [:]
        for key in keys { if let k = MessageKey.split(key) { byAccount[k.account, default: []].append(k.message) } }
        for (accountID, ids) in byAccount {
            do { try await account(accountID)?.engine.deleteForever(ids: ids) }
            catch {
                // Permanent deletion needs the full mail scope; fall back to leaving them in Trash.
                errorMessage = "Messages in Trash are deleted by Gmail automatically after 30 days."
            }
        }
    }

    func junk(_ keys: [String]? = nil) {
        let keys = targets(keys)
        guard !keys.isEmpty else { return }
        let isSpam = selectedMailbox?.labelID == "SPAM"
        advanceSelection(removing: keys)
        Task {
            if isSpam { await modify(keys, add: ["INBOX"], remove: ["SPAM"]) }
            else { await modify(keys, add: ["SPAM"], remove: ["INBOX"]) }
        }
    }

    /// Drag & drop / "Move to" entry point.
    @discardableResult
    func move(_ keys: [String], from source: MailboxRef?, to target: MailboxRef, copy: Bool) -> Bool {
        guard let targetAccount = target.accountID else { return false }
        let sameAccount = keys.filter { MessageKey.split($0)?.account.lowercased() == targetAccount.lowercased() }
        guard !sameAccount.isEmpty else {
            errorMessage = "Messages can only be moved to mailboxes in the same account."
            return false
        }
        guard let change = MoveRules.change(from: source?.labelID, to: target.labelID, copy: copy) else { return false }
        if change.remove.contains(where: { $0 == source?.labelID }) {
            advanceSelection(removing: sameAccount)
        }
        Task { await modify(sameAccount, add: change.add, remove: change.remove) }
        return true
    }

    func markAllRead(in box: MailboxRef) async {
        for account in accountsFor(box) {
            await runSync(account) {
                var ids: [String] = []
                var token: String?
                repeat {
                    let page = try await account.api.listMessages(labelId: box.labelID == MailboxID.allMail ? nil : box.labelID,
                                                                  query: "is:unread", pageToken: token, maxResults: 500)
                    ids += (page.messages ?? []).map(\.id)
                    token = page.nextPageToken
                } while token != nil && ids.count < 20_000
                try await account.engine.modify(ids: ids, add: [], remove: ["UNREAD"])
            }
        }
    }

    // MARK: Labels / folders

    func createMailbox(account: Account, parentPath: String?, name: String) async {
        let full = MailboxTreeBuilder.labelName(parentPath: parentPath, name: name.trimmingCharacters(in: .whitespaces))
        do {
            _ = try await account.api.createLabel(name: full)
            try await account.engine.refreshLabels()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Renames a label and every nested label under it (Gmail stores paths in names).
    func renameMailbox(account: Account, node: MailboxNode, to newName: String) async {
        let oldPath = node.path
        let parent = oldPath.split(separator: "/").dropLast().joined(separator: "/")
        let newPath = parent.isEmpty ? newName : "\(parent)/\(newName)"
        await reparent(account: account, oldPath: oldPath, newPath: newPath)
    }

    /// Moves a folder (and its children) under another folder.
    func moveMailbox(account: Account, path: String, under newParent: String?) async {
        let leaf = path.split(separator: "/").last.map(String.init) ?? path
        let newPath = MailboxTreeBuilder.labelName(parentPath: newParent, name: leaf)
        guard newPath.lowercased() != path.lowercased(),
              !(newParent ?? "").lowercased().hasPrefix(path.lowercased() + "/"),
              (newParent ?? "").lowercased() != path.lowercased() else { return }
        await reparent(account: account, oldPath: path, newPath: newPath)
    }

    private func reparent(account: Account, oldPath: String, newPath: String) async {
        let affected = account.labels.filter {
            !$0.isSystem && ($0.name.lowercased() == oldPath.lowercased() || $0.name.lowercased().hasPrefix(oldPath.lowercased() + "/"))
        }
        // Rename parents before children so Gmail never sees an orphan conflict.
        do {
            for label in affected.sorted(by: { $0.name.count < $1.name.count }) {
                let suffix = label.name.dropFirst(oldPath.count)
                _ = try await account.api.patchLabel(id: label.id, .init(name: newPath + suffix))
            }
            try await account.engine.refreshLabels()
        } catch {
            errorMessage = error.localizedDescription
            try? await account.engine.refreshLabels()
        }
    }

    func deleteMailbox(account: Account, node: MailboxNode) async {
        let affected = account.labels.filter {
            !$0.isSystem && ($0.name.lowercased() == node.path.lowercased() || $0.name.lowercased().hasPrefix(node.path.lowercased() + "/"))
        }
        do {
            for label in affected.sorted(by: { $0.name.count > $1.name.count }) {
                try await account.api.deleteLabel(id: label.id)
            }
            if selectedMailbox?.accountID == account.id, affected.contains(where: { $0.id == selectedMailbox?.labelID }) {
                selectedMailbox = MailboxRef(accountID: account.id, labelID: "INBOX")
            }
            try await account.engine.refreshLabels()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Search

    func searchChanged() {
        searchTask?.cancel()
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            Task { await reloadList() }
            return
        }
        searchTask = Task {
            // Instant local results from the cache…
            await refreshSearchFromCache()
            // …then Gmail's server-side search after a short debounce.
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await runServerSearch(query)
        }
    }

    func submitSearch() {
        searchTask?.cancel()
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        searchTask = Task { await runServerSearch(query) }
    }

    private var serverResults: [String: [String]] = [:] // accountID -> ordered ids
    private var serverQuery = ""

    private var searchAccounts: [Account] {
        if searchScope == .currentMailbox, let box = selectedMailbox { return accountsFor(box) }
        return accounts
    }

    private var searchLabel: String? {
        guard searchScope == .currentMailbox, let label = selectedMailbox?.labelID, label != MailboxID.allMail else { return nil }
        return label
    }

    private func refreshSearchFromCache() async {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        var merged: [MessageSummary] = []
        if serverQuery == query, !serverResults.isEmpty {
            for account in searchAccounts {
                merged += await account.store.messages(ids: serverResults[account.id] ?? [])
            }
            // Gmail operators like from: or has: can't run locally; trust the server.
        } else if !query.contains(":") {
            for account in searchAccounts {
                merged += await account.store.searchLocal(query, label: searchLabel)
            }
        }
        merged.sort { $0.date > $1.date }
        if isSearching { messages = merged }
    }

    private func runServerSearch(_ query: String) async {
        searchInFlight = true
        defer { searchInFlight = false }
        var results: [String: [String]] = [:]
        await withTaskGroup(of: (String, [String]).self) { group in
            for account in searchAccounts {
                let label = searchLabel
                group.addTask {
                    let ids = (try? await account.engine.search(query: query, mailbox: label)) ?? []
                    return (await account.id, ids)
                }
            }
            for await (id, ids) in group { results[id] = ids }
        }
        guard !Task.isCancelled, searchText.trimmingCharacters(in: .whitespaces) == query else { return }
        serverQuery = query
        serverResults = results
        await refreshSearchFromCache()
    }

    // MARK: Compose

    func newDraft(accountID: String? = nil) -> UUID {
        let account = self.account(accountID ?? selectedMailbox?.accountID) ?? accounts.first
        let draft = ComposeDraft(accountID: account?.id ?? "", fromEmail: account?.defaultSendAs?.sendAsEmail ?? account?.id ?? "")
        drafts[draft.id] = draft
        return draft.id
    }

    func replyDraft(to key: String, all: Bool) async -> UUID? {
        guard let summary = await cachedSummary(key), let account = account(summary.accountID) else { return nil }
        let body = try? await body(for: key)
        let me = Set(account.sendAs.map { $0.sendAsEmail.lowercased() } + [account.id.lowercased()])
        let replyTo = body?.header("Reply-To").flatMap { AddressParser.parseList($0).first }
        let isFromMe = me.contains(summary.from.email.lowercased())

        var to: [EmailAddress] = isFromMe ? AddressParser.parseList(summary.to) : [replyTo ?? summary.from]
        var cc: [EmailAddress] = []
        if all {
            let others = (AddressParser.parseList(summary.to) + AddressParser.parseList(summary.cc))
                .filter { !me.contains($0.email.lowercased()) }
            if isFromMe { cc = AddressParser.parseList(summary.cc).filter { !me.contains($0.email.lowercased()) } }
            else { cc = others.filter { a in !to.contains { $0.email.lowercased() == a.email.lowercased() } } }
        }
        if to.isEmpty { to = [summary.from] }

        let sender = (AddressParser.parseList(summary.to) + AddressParser.parseList(summary.cc))
            .first { me.contains($0.email.lowercased()) }?.email ?? account.defaultSendAs?.sendAsEmail ?? account.id

        var draft = ComposeDraft(kind: all ? .replyAll : .reply, accountID: account.id, fromEmail: sender)
        draft.to = to.map(MIMEBuilder.formatAddress).joined(separator: ", ")
        draft.cc = cc.map(MIMEBuilder.formatAddress).joined(separator: ", ")
        draft.showCcBcc = !cc.isEmpty
        draft.subject = ComposeDraft.prefixed(summary.subject, "Re:")
        draft.threadID = summary.threadID
        draft.inReplyTo = summary.rfcMessageID.isEmpty ? nil : summary.rfcMessageID
        draft.references = [summary.references, summary.rfcMessageID].filter { !$0.isEmpty }.joined(separator: " ")
        let attribution = "On \(summary.date.formatted(date: .abbreviated, time: .shortened)), \(MIMEBuilder.formatAddress(summary.from)) wrote:"
        let originalHTML = body?.html ?? HTMLEntities.escape(body?.text ?? summary.snippet).replacingOccurrences(of: "\n", with: "<br>")
        draft.quotedHTML = "<div class=\"gmail_quote\"><div dir=\"ltr\" class=\"gmail_attr\">\(HTMLEntities.escape(attribution))<br></div><blockquote class=\"gmail_quote\" style=\"margin:0px 0px 0px 0.8ex;border-left:1px solid rgb(204,204,204);padding-left:1ex\">\(originalHTML)</blockquote></div>"
        let originalText = body?.text ?? body?.html.map(HTMLEntities.plainText(fromHTML:)) ?? summary.snippet
        draft.quotedText = attribution + "\n" + originalText.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
        drafts[draft.id] = draft
        return draft.id
    }

    func forwardDraft(of key: String) async -> UUID? {
        guard let summary = await cachedSummary(key), let account = account(summary.accountID) else { return nil }
        let body = try? await body(for: key)
        var draft = ComposeDraft(kind: .forward, accountID: account.id, fromEmail: account.defaultSendAs?.sendAsEmail ?? account.id)
        draft.subject = ComposeDraft.prefixed(summary.subject, "Fwd:")
        let header = """
        ---------- Forwarded message ---------
        From: \(MIMEBuilder.formatAddress(summary.from))
        Date: \(summary.date.formatted(date: .complete, time: .shortened))
        Subject: \(summary.subject)
        To: \(summary.to)
        """ + (summary.cc.isEmpty ? "" : "\nCc: \(summary.cc)")
        let originalHTML = body?.html ?? HTMLEntities.escape(body?.text ?? summary.snippet).replacingOccurrences(of: "\n", with: "<br>")
        draft.quotedHTML = "<div class=\"gmail_quote\">\(HTMLEntities.escape(header).replacingOccurrences(of: "\n", with: "<br>"))<br><br>\(originalHTML)</div>"
        draft.quotedText = header + "\n\n" + (body?.text ?? body?.html.map(HTMLEntities.plainText(fromHTML:)) ?? summary.snippet)
        draft.forwardedAttachments = (body?.visibleAttachments ?? []).map { ForwardedAttachment(messageID: summary.messageID, info: $0) }
        drafts[draft.id] = draft
        return draft.id
    }

    func send(_ draft: ComposeDraft) async throws {
        guard let account = account(draft.accountID) else { throw AuthError.notSignedIn }
        let sendAs = account.sendAs.first { $0.sendAsEmail.lowercased() == draft.fromEmail.lowercased() } ?? account.defaultSendAs
        let from = EmailAddress(name: sendAs?.displayName ?? "", email: sendAs?.sendAsEmail ?? account.id)
        var message = draft.outgoing(from: from, signatureHTML: sendAs?.signature)
        for f in draft.forwardedAttachments {
            let data = try await account.engine.attachmentData(messageID: f.messageID, attachment: f.info)
            message.attachments.append(OutgoingAttachment(filename: f.info.filename, mimeType: f.info.mimeType, data: data))
        }
        guard !(message.to + message.cc + message.bcc).isEmpty else {
            throw NSError(domain: "GNative", code: 1, userInfo: [NSLocalizedDescriptionKey: "Add at least one recipient."])
        }
        let raw = MIMEBuilder.build(message)
        _ = try await account.api.send(raw: raw, threadId: draft.threadID)
        if let draftID = draft.gmailDraftID { try? await account.api.deleteDraft(id: draftID) }
        drafts[draft.id] = nil
        Task { await runSync(account) { try await account.engine.incrementalSync() } }
    }

    func saveDraft(_ draft: ComposeDraft) async throws -> String {
        guard let account = account(draft.accountID) else { throw AuthError.notSignedIn }
        let sendAs = account.sendAs.first { $0.sendAsEmail.lowercased() == draft.fromEmail.lowercased() } ?? account.defaultSendAs
        let from = EmailAddress(name: sendAs?.displayName ?? "", email: sendAs?.sendAsEmail ?? account.id)
        let raw = MIMEBuilder.build(draft.outgoing(from: from, signatureHTML: sendAs?.signature))
        let saved = try await account.api.saveDraft(id: draft.gmailDraftID, raw: raw, threadId: draft.threadID)
        Task { await runSync(account) { try await account.engine.incrementalSync() } }
        return saved.id ?? ""
    }

    func addressSuggestions(prefix: String, accountID: String) async -> [EmailAddress] {
        guard prefix.count >= 2, let account = account(accountID) else { return [] }
        let all = await account.store.recentAddresses()
        let p = prefix.lowercased()
        var seen = Set<String>()
        // Contacts first (they have proper names), then people you've corresponded with.
        let fromContacts = contacts?.addressSuggestions(prefix: prefix) ?? []
        let recent = all.filter { $0.email.lowercased().contains(p) || $0.name.lowercased().contains(p) }
        return Array((fromContacts + recent).filter { seen.insert($0.email.lowercased()).inserted }.prefix(8))
    }

    // MARK: Attachments

    func saveAttachment(_ attachment: AttachmentInfo, messageKey: String, to url: URL) async {
        guard let k = MessageKey.split(messageKey), let account = account(k.account) else { return }
        do {
            let data = try await account.engine.attachmentData(messageID: k.message, attachment: attachment)
            try data.write(to: url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func openAttachment(_ attachment: AttachmentInfo, messageKey: String) async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("GNative-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(attachment.filename.replacingOccurrences(of: "/", with: "-"))
        await saveAttachment(attachment, messageKey: messageKey, to: url)
        NSWorkspace.shared.open(url)
    }

    // MARK: Notifications & badge

    private func notify(_ messages: [MessageSummary], account: Account) {
        guard UserDefaults.standard.object(forKey: "notifications") as? Bool ?? true else { return }
        for m in messages.prefix(5) {
            let content = UNMutableNotificationContent()
            content.title = m.from.display
            content.subtitle = m.subject
            content.body = m.snippet
            content.sound = .default
            content.threadIdentifier = account.id
            content.userInfo = ["key": m.id]
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: m.id, content: content, trigger: nil))
        }
    }

    func updateDockBadge() {
        let total = accounts.map(\.unreadInbox).reduce(0, +)
        NSApp.dockTile.badgeLabel = total > 0 ? String(total) : nil
    }
}
