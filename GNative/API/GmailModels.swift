import Foundation

// MARK: - Core resources

struct GLabel: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var type: String?
    var messageListVisibility: String?
    var labelListVisibility: String?
    var messagesTotal: Int?
    var messagesUnread: Int?
    var threadsTotal: Int?
    var threadsUnread: Int?
    var color: LabelColor?

    struct LabelColor: Codable, Hashable, Sendable {
        var textColor: String?
        var backgroundColor: String?
    }

    var isSystem: Bool { type == "system" }
}

struct GLabelList: Codable { var labels: [GLabel]? }

struct GMessageRef: Codable, Hashable, Sendable {
    var id: String
    var threadId: String
}

struct GMessageList: Codable, Sendable {
    var messages: [GMessageRef]?
    var nextPageToken: String?
    var resultSizeEstimate: Int?
}

struct GHeader: Codable, Hashable, Sendable {
    var name: String
    var value: String
}

struct GBody: Codable, Hashable, Sendable {
    var attachmentId: String?
    var size: Int?
    var data: String?
}

struct GPart: Codable, Hashable, Sendable {
    var partId: String?
    var mimeType: String?
    var filename: String?
    var headers: [GHeader]?
    var body: GBody?
    var parts: [GPart]?

    func header(_ name: String) -> String? {
        headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

struct GMessage: Codable, Hashable, Sendable {
    var id: String
    var threadId: String?
    var labelIds: [String]?
    var snippet: String?
    var historyId: String?
    var internalDate: String?
    var sizeEstimate: Int?
    var payload: GPart?
    var raw: String?
}

struct GProfile: Codable, Sendable {
    var emailAddress: String
    var messagesTotal: Int?
    var threadsTotal: Int?
    var historyId: String
}

struct GHistoryList: Codable, Sendable {
    var history: [GHistory]?
    var nextPageToken: String?
    var historyId: String?
}

struct GHistory: Codable, Sendable {
    var id: String
    var messages: [GMinimalMessage]?
    var messagesAdded: [Wrapped]?
    var messagesDeleted: [Wrapped]?
    var labelsAdded: [LabelChange]?
    var labelsRemoved: [LabelChange]?

    struct Wrapped: Codable, Sendable { var message: GMinimalMessage }
    struct LabelChange: Codable, Sendable {
        var message: GMinimalMessage
        var labelIds: [String]?
    }
}

struct GMinimalMessage: Codable, Sendable {
    var id: String
    var threadId: String?
    var labelIds: [String]?
}

struct GWatchResponse: Codable, Sendable {
    var historyId: String
    var expiration: String
}

struct GAttachmentData: Codable, Sendable {
    var size: Int?
    var data: String?
}

struct GDraft: Codable, Sendable {
    var id: String?
    var message: GMessage?
}

// MARK: - Settings

struct GFilter: Codable, Hashable, Sendable {
    var id: String?
    var criteria: Criteria?
    var action: Action?

    struct Criteria: Codable, Hashable, Sendable {
        var from: String?
        var to: String?
        var subject: String?
        var query: String?
        var negatedQuery: String?
        var hasAttachment: Bool?
        var excludeChats: Bool?
        var size: Int?
        var sizeComparison: String? // "larger" | "smaller"
    }

    struct Action: Codable, Hashable, Sendable {
        var addLabelIds: [String]?
        var removeLabelIds: [String]?
        var forward: String?
    }

    /// Equivalent Gmail search query, used to preview which messages match.
    var searchQuery: String {
        guard let c = criteria else { return "" }
        var parts: [String] = []
        func quote(_ s: String) -> String { s.contains(" ") && !s.hasPrefix("(") ? "(\(s))" : s }
        if let v = c.from, !v.isEmpty { parts.append("from:\(quote(v))") }
        if let v = c.to, !v.isEmpty { parts.append("to:\(quote(v))") }
        if let v = c.subject, !v.isEmpty { parts.append("subject:\(quote(v))") }
        if let v = c.query, !v.isEmpty { parts.append(v) }
        if let v = c.negatedQuery, !v.isEmpty { parts.append("-{\(v)}") }
        if c.hasAttachment == true { parts.append("has:attachment") }
        if let size = c.size, size > 0 {
            parts.append("\(c.sizeComparison == "smaller" ? "smaller" : "larger"):\(size)")
        }
        return parts.joined(separator: " ")
    }
}

struct GFilterList: Codable { var filter: [GFilter]? }

struct GVacation: Codable, Hashable, Sendable {
    var enableAutoReply: Bool?
    var responseSubject: String?
    var responseBodyPlainText: String?
    var responseBodyHtml: String?
    var restrictToContacts: Bool?
    var restrictToDomain: Bool?
    var startTime: String?
    var endTime: String?
}

struct GSendAs: Codable, Hashable, Sendable, Identifiable {
    var sendAsEmail: String
    var displayName: String?
    var replyToAddress: String?
    var signature: String?
    var isPrimary: Bool?
    var isDefault: Bool?
    var treatAsAlias: Bool?
    var verificationStatus: String?
    var id: String { sendAsEmail }
}

struct GSendAsList: Codable { var sendAs: [GSendAs]? }

struct GAutoForwarding: Codable, Hashable, Sendable {
    var enabled: Bool?
    var emailAddress: String?
    var disposition: String?
}

struct GForwardingAddress: Codable, Hashable, Sendable, Identifiable {
    var forwardingEmail: String
    var verificationStatus: String?
    var id: String { forwardingEmail }
}

struct GForwardingAddressList: Codable { var forwardingAddresses: [GForwardingAddress]? }

struct GImap: Codable, Hashable, Sendable {
    var enabled: Bool?
    var autoExpunge: Bool?
    var expungeBehavior: String?
    var maxFolderSize: Int?
}

struct GPop: Codable, Hashable, Sendable {
    var accessWindow: String?
    var disposition: String?
}

struct GLanguage: Codable, Hashable, Sendable {
    var displayLanguage: String?
}

struct EmptyResponse: Codable, Sendable {}
