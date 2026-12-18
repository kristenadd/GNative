import Foundation

enum MessageFormat: String { case minimal, metadata, full, raw }

/// Typed wrapper over the Gmail REST API (users/me).
final class GmailAPI: @unchecked Sendable {
    let client: GoogleClient
    private let base = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/")!

    static let metadataHeaders = ["From", "To", "Cc", "Subject", "Message-ID", "References", "List-Unsubscribe"]
    static let metadataFields = "id,threadId,labelIds,snippet,internalDate,historyId,sizeEstimate,payload(mimeType,headers)"

    init(client: GoogleClient) { self.client = client }

    private func url(_ path: String, _ query: [URLQueryItem] = []) -> URL {
        var comps = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        return comps.url!
    }

    // MARK: Profile & labels

    func profile() async throws -> GProfile {
        try await client.json("GET", url("profile"))
    }

    func labels() async throws -> [GLabel] {
        let list: GLabelList = try await client.json("GET", url("labels"))
        return list.labels ?? []
    }

    /// Fetches full label resources (with counts) for many labels in one batch.
    func labelsWithCounts(ids: [String]) async throws -> [GLabel] {
        var out: [GLabel] = []
        for chunk in ids.chunked(25) {
            let items = chunk.enumerated().map { i, id in
                BatchItem(id: String(i), path: "/gmail/v1/users/me/labels/\(id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id)")
            }
            let results = try await client.batch(items)
            for r in results.values where r.status == 200 {
                if let l = try? JSONDecoder().decode(GLabel.self, from: r.body) { out.append(l) }
            }
        }
        return out
    }

    struct LabelBody: Encodable {
        var name: String?
        var labelListVisibility: String?
        var messageListVisibility: String?
        var color: GLabel.LabelColor?
    }

    func createLabel(name: String) async throws -> GLabel {
        try await client.json("POST", url("labels"), body: LabelBody(name: name, labelListVisibility: "labelShow", messageListVisibility: "show"))
    }

    func patchLabel(id: String, _ body: LabelBody) async throws -> GLabel {
        try await client.json("PATCH", url("labels/\(id)"), body: body)
    }

    func deleteLabel(id: String) async throws {
        let _: EmptyResponse = try await client.json("DELETE", url("labels/\(id)"))
    }

    // MARK: Messages

    func listMessages(labelId: String?, query: String? = nil, pageToken: String? = nil, maxResults: Int = 100) async throws -> GMessageList {
        var q: [URLQueryItem] = [.init(name: "maxResults", value: String(maxResults))]
        if let labelId, labelId != MailboxID.allMail { q.append(.init(name: "labelIds", value: labelId)) }
        if let query, !query.isEmpty { q.append(.init(name: "q", value: query)) }
        if let pageToken { q.append(.init(name: "pageToken", value: pageToken)) }
        if labelId == "SPAM" || labelId == "TRASH" { q.append(.init(name: "includeSpamTrash", value: "true")) }
        return try await client.json("GET", url("messages", q))
    }

    func message(id: String, format: MessageFormat = .full) async throws -> GMessage {
        try await client.json("GET", url("messages/\(id)", [.init(name: "format", value: format.rawValue)]))
    }

    private func messagePath(_ id: String, format: MessageFormat) -> String {
        var path = "/gmail/v1/users/me/messages/\(id)?format=\(format.rawValue)"
        switch format {
        case .metadata:
            for h in Self.metadataHeaders { path += "&metadataHeaders=\(h)" }
            path += "&fields=" + (Self.metadataFields.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
        case .minimal:
            path += "&fields=id,threadId,labelIds,historyId"
        default: break
        }
        return path
    }

    /// Fetches many messages using batch requests (50 per batch, a few in parallel).
    /// Returns found messages and the IDs that no longer exist.
    func batchGetMessages(ids: [String], format: MessageFormat) async throws -> (messages: [GMessage], missing: [String]) {
        guard !ids.isEmpty else { return ([], []) }
        // 25 messages = 125 units: one batch fits in the request pacer's burst allowance.
        let chunks = ids.chunked(25)
        var found: [GMessage] = []
        var missing: [String] = []
        try await withThrowingTaskGroup(of: ([GMessage], [String]).self) { group in
            var iterator = chunks.makeIterator()
            func addNext() -> Bool {
                guard let chunk = iterator.next() else { return false }
                group.addTask {
                    let items = chunk.map { BatchItem(id: $0, path: self.messagePath($0, format: format)) }
                    let results = try await self.client.batch(items)
                    var msgs: [GMessage] = []
                    var gone: [String] = []
                    let decoder = JSONDecoder()
                    for id in chunk {
                        guard let r = results[id] else { continue }
                        if r.status == 200, let m = try? decoder.decode(GMessage.self, from: r.body) { msgs.append(m) }
                        else if r.status == 404 || r.status == 400 { gone.append(id) }
                    }
                    return (msgs, gone)
                }
                return true
            }
            _ = addNext()
            while let (msgs, gone) = try await group.next() {
                found += msgs
                missing += gone
                _ = addNext()
            }
        }
        return (found, missing)
    }

    struct BatchModifyBody: Encodable {
        var ids: [String]
        var addLabelIds: [String]
        var removeLabelIds: [String]
    }

    func batchModify(ids: [String], add: [String], remove: [String]) async throws {
        for chunk in ids.chunked(1000) {
            let _: EmptyResponse = try await client.json("POST", url("messages/batchModify"),
                                                         body: BatchModifyBody(ids: chunk, addLabelIds: add, removeLabelIds: remove))
        }
    }

    struct IDs: Encodable { var ids: [String] }

    func batchDelete(ids: [String]) async throws {
        for chunk in ids.chunked(1000) {
            let _: EmptyResponse = try await client.json("POST", url("messages/batchDelete"), body: IDs(ids: chunk))
        }
    }

    func attachment(messageId: String, attachmentId: String) async throws -> Data {
        let a: GAttachmentData = try await client.json("GET", url("messages/\(messageId)/attachments/\(attachmentId)"))
        return a.data.flatMap { Data(base64URLEncoded: $0) } ?? Data()
    }

    struct RawBody: Encodable {
        var raw: String
        var threadId: String?
    }

    func send(raw: Data, threadId: String?) async throws -> GMessage {
        try await client.json("POST", url("messages/send"), body: RawBody(raw: raw.base64URLEncodedString(), threadId: threadId))
    }

    struct DraftBody: Encodable {
        var id: String?
        var message: RawBody
    }

    func saveDraft(id: String?, raw: Data, threadId: String?) async throws -> GDraft {
        let body = DraftBody(id: id, message: RawBody(raw: raw.base64URLEncodedString(), threadId: threadId))
        if let id { return try await client.json("PUT", url("drafts/\(id)"), body: body) }
        return try await client.json("POST", url("drafts"), body: body)
    }

    func deleteDraft(id: String) async throws {
        let _: EmptyResponse = try await client.json("DELETE", url("drafts/\(id)"))
    }

    // MARK: History & push

    func history(startHistoryId: String, pageToken: String?) async throws -> GHistoryList {
        var q: [URLQueryItem] = [.init(name: "startHistoryId", value: startHistoryId), .init(name: "maxResults", value: "500")]
        if let pageToken { q.append(.init(name: "pageToken", value: pageToken)) }
        return try await client.json("GET", url("history", q))
    }

    struct WatchBody: Encodable {
        var topicName: String
        var labelFilterBehavior = "exclude"
        var labelIds: [String] = ["SPAM"]
    }

    func watch(topicName: String) async throws -> GWatchResponse {
        try await client.json("POST", url("watch"), body: WatchBody(topicName: topicName))
    }

    func stopWatch() async throws {
        let _: EmptyResponse = try await client.json("POST", url("stop"))
    }

    // MARK: Settings

    func filters() async throws -> [GFilter] {
        let list: GFilterList = try await client.json("GET", url("settings/filters"))
        return list.filter ?? []
    }

    func createFilter(_ filter: GFilter) async throws -> GFilter {
        var f = filter
        f.id = nil
        return try await client.json("POST", url("settings/filters"), body: f)
    }

    func deleteFilter(id: String) async throws {
        let _: EmptyResponse = try await client.json("DELETE", url("settings/filters/\(id)"))
    }

    func vacation() async throws -> GVacation { try await client.json("GET", url("settings/vacation")) }
    func updateVacation(_ v: GVacation) async throws -> GVacation { try await client.json("PUT", url("settings/vacation"), body: v) }

    func sendAs() async throws -> [GSendAs] {
        let list: GSendAsList = try await client.json("GET", url("settings/sendAs"))
        return list.sendAs ?? []
    }

    func patchSendAs(_ s: GSendAs) async throws -> GSendAs {
        let email = s.sendAsEmail.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? s.sendAsEmail
        return try await client.json("PATCH", url("settings/sendAs/\(email)"), body: s)
    }

    func forwardingAddresses() async throws -> [GForwardingAddress] {
        let list: GForwardingAddressList = try await client.json("GET", url("settings/forwardingAddresses"))
        return list.forwardingAddresses ?? []
    }

    func autoForwarding() async throws -> GAutoForwarding { try await client.json("GET", url("settings/autoForwarding")) }
    func imap() async throws -> GImap { try await client.json("GET", url("settings/imap")) }
    func updateImap(_ v: GImap) async throws -> GImap { try await client.json("PUT", url("settings/imap"), body: v) }
    func pop() async throws -> GPop { try await client.json("GET", url("settings/pop")) }
    func updatePop(_ v: GPop) async throws -> GPop { try await client.json("PUT", url("settings/pop"), body: v) }
    func language() async throws -> GLanguage { try await client.json("GET", url("settings/language")) }
    func updateLanguage(_ v: GLanguage) async throws -> GLanguage { try await client.json("PUT", url("settings/language"), body: v) }
}

extension Array {
    func chunked(_ size: Int) -> [[Element]] {
        guard size > 0, !isEmpty else { return isEmpty ? [] : [self] }
        return stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
