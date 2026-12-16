import Foundation

struct ForwardedAttachment: Hashable, Sendable {
    var messageID: String
    var info: AttachmentInfo
}

struct ComposeDraft: Identifiable, Hashable {
    enum Kind: Hashable { case new, reply, replyAll, forward }

    var id = UUID()
    var kind: Kind = .new
    var accountID: String
    var fromEmail: String
    var to = ""
    var cc = ""
    var bcc = ""
    var subject = ""
    var body = ""
    var quotedHTML: String?
    var quotedText: String?
    var threadID: String?
    var inReplyTo: String?
    var references: String?
    var attachments: [OutgoingAttachment] = []
    var forwardedAttachments: [ForwardedAttachment] = []
    var gmailDraftID: String?
    var showCcBcc = false

    var isEmpty: Bool {
        to.isEmpty && cc.isEmpty && bcc.isEmpty && subject.isEmpty && body.isEmpty && attachments.isEmpty
    }

    static func prefixed(_ subject: String, _ prefix: String) -> String {
        let lower = subject.lowercased()
        if lower.hasPrefix(prefix.lowercased()) { return subject }
        return "\(prefix) \(subject)"
    }

    /// Builds the outgoing message, appending the signature and the quoted original.
    func outgoing(from sender: EmailAddress, signatureHTML: String?) -> OutgoingMessage {
        var text = body
        var html = "<div dir=\"ltr\">" + HTMLEntities.escape(body)
            .replacingOccurrences(of: "\n", with: "<br>") + "</div>"

        if let sig = signatureHTML, !sig.isEmpty {
            text += "\n\n-- \n" + HTMLEntities.plainText(fromHTML: sig)
            html += "<br><div class=\"gmail_signature\">\(sig)</div>"
        }
        if let quotedText { text += "\n\n" + quotedText }
        if let quotedHTML { html += "<br>" + quotedHTML }

        return OutgoingMessage(
            from: sender,
            to: AddressParser.parseList(to),
            cc: AddressParser.parseList(cc),
            bcc: AddressParser.parseList(bcc),
            subject: subject,
            textBody: text,
            htmlBody: html,
            inReplyTo: inReplyTo,
            references: references,
            attachments: attachments
        )
    }
}
