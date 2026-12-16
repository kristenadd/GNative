import Foundation

/// Identifiers for synthetic mailboxes.
enum MailboxID {
    /// "All Mail" (Gmail's archive) — every message not in Spam or Trash.
    static let allMail = "ALL"
}

/// A lightweight row used by the message list. Stored in SQLite per account.
struct MessageSummary: Identifiable, Hashable, Sendable {
    var accountID: String
    var messageID: String
    var threadID: String
    var date: Date
    var from: EmailAddress
    var to: String
    var cc: String
    var subject: String
    var snippet: String
    var labelIDs: Set<String>
    var hasAttachment: Bool
    var rfcMessageID: String
    var references: String
    var size: Int

    /// Globally unique across accounts.
    var id: String { MessageKey.make(accountID, messageID) }

    var isUnread: Bool { labelIDs.contains("UNREAD") }
    var isStarred: Bool { labelIDs.contains("STARRED") }
    var isImportant: Bool { labelIDs.contains("IMPORTANT") }

    /// Builds a summary from a `format=metadata` (or full) Gmail message.
    static func from(_ m: GMessage, accountID: String) -> MessageSummary {
        let headers = m.payload?.headers ?? []
        func h(_ name: String) -> String {
            headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value ?? ""
        }
        let from = AddressParser.parse(h("From")) ?? EmailAddress(name: "", email: "")
        let ms = Double(m.internalDate ?? "0") ?? 0
        let mime = m.payload?.mimeType?.lowercased() ?? ""
        let hasAttachment = mime == "multipart/mixed" || (m.payload?.parts?.contains { !($0.filename ?? "").isEmpty } ?? false)
        return MessageSummary(
            accountID: accountID,
            messageID: m.id,
            threadID: m.threadId ?? m.id,
            date: Date(timeIntervalSince1970: ms / 1000),
            from: from,
            to: h("To"),
            cc: h("Cc"),
            subject: h("Subject"),
            snippet: HTMLEntities.decode(m.snippet ?? ""),
            labelIDs: Set(m.labelIds ?? []),
            hasAttachment: hasAttachment,
            rfcMessageID: h("Message-ID"),
            references: h("References"),
            size: m.sizeEstimate ?? 0
        )
    }
}

enum MessageKey {
    static func make(_ account: String, _ message: String) -> String { "\(account)|\(message)" }
    static func split(_ key: String) -> (account: String, message: String)? {
        guard let bar = key.lastIndex(of: "|") else { return nil }
        return (String(key[..<bar]), String(key[key.index(after: bar)...]))
    }
}

struct AttachmentInfo: Codable, Hashable, Identifiable, Sendable {
    var partId: String
    var filename: String
    var mimeType: String
    var size: Int
    var attachmentId: String?
    var inlineData: String?
    var contentId: String?
    var isInline: Bool
    var id: String { partId }
}

/// Parsed body of a message, cached in SQLite.
struct MessageBody: Codable, Hashable, Sendable {
    var html: String?
    var text: String?
    var attachments: [AttachmentInfo]
    var headers: [GHeader]

    func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    var visibleAttachments: [AttachmentInfo] {
        attachments.filter { !$0.isInline || !(html?.contains("cid:\($0.contentId ?? "\u{0}")") ?? false) }
    }
}

enum MessageParser {
    static func parse(_ message: GMessage) -> MessageBody {
        var html: [String] = []
        var text: [String] = []
        var attachments: [AttachmentInfo] = []

        func walk(_ part: GPart) {
            let mime = part.mimeType?.lowercased() ?? ""
            let filename = part.filename ?? ""
            let disposition = part.header("Content-Disposition")?.lowercased() ?? ""
            let contentId = part.header("Content-ID")?.trimmingCharacters(in: CharacterSet(charactersIn: "<> "))

            if let children = part.parts, mime.hasPrefix("multipart/") {
                if mime == "multipart/alternative" {
                    // Prefer the richest alternative (last), but keep a plain-text fallback.
                    let htmlChild = children.last { ($0.mimeType ?? "").lowercased().contains("html") || ($0.mimeType ?? "").lowercased().hasPrefix("multipart/") }
                    let textChild = children.first { ($0.mimeType ?? "").lowercased() == "text/plain" }
                    if let htmlChild { walk(htmlChild) }
                    if let textChild, htmlChild == nil || textChild != htmlChild { walk(textChild) }
                } else {
                    children.forEach(walk)
                }
                return
            }

            let isAttachment = !filename.isEmpty || disposition.hasPrefix("attachment")
            if isAttachment || (!mime.hasPrefix("text/") && part.body?.attachmentId != nil) {
                attachments.append(AttachmentInfo(
                    partId: part.partId ?? UUID().uuidString,
                    filename: filename.isEmpty ? (contentId ?? "attachment") : filename,
                    mimeType: mime,
                    size: part.body?.size ?? 0,
                    attachmentId: part.body?.attachmentId,
                    inlineData: part.body?.data,
                    contentId: contentId,
                    isInline: disposition.hasPrefix("inline") || (contentId != nil && !disposition.hasPrefix("attachment"))
                ))
                return
            }

            guard let raw = part.body?.data, let data = Data(base64URLEncoded: raw) else { return }
            let charset = MIMEHeader.parameter("charset", in: part.header("Content-Type"))
            let decoded = Charset.decode(data, charset: charset)
            if mime == "text/html" { html.append(decoded) }
            else if mime == "text/plain" || mime.isEmpty { text.append(decoded) }
        }

        if let payload = message.payload { walk(payload) }
        return MessageBody(
            html: html.isEmpty ? nil : html.joined(separator: "<hr>"),
            text: text.isEmpty ? nil : text.joined(separator: "\n\n"),
            attachments: attachments,
            headers: message.payload?.headers ?? []
        )
    }
}
