import Foundation
import UniformTypeIdentifiers

struct OutgoingAttachment: Hashable, Codable, Sendable, Identifiable {
    var id = UUID()
    var filename: String
    var mimeType: String
    var data: Data

    static func mimeType(forFilename name: String) -> String {
        let ext = (name as NSString).pathExtension
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }
}

/// An image embedded in the message body, referenced from the HTML as `cid:<contentID>`.
struct InlineImage: Hashable, Sendable, Identifiable {
    var id = UUID()
    var filename: String
    var mimeType: String
    var data: Data
    var pixelWidth: Int
    var pixelHeight: Int
    /// Width in CSS pixels the image is shown at in the message.
    var displayWidth: Int

    var contentID: String { "\(id.uuidString.lowercased())@gnative" }

    var displayHeight: Int {
        pixelWidth > 0 ? Int((Double(displayWidth) * Double(pixelHeight) / Double(pixelWidth)).rounded()) : displayWidth
    }
}

struct OutgoingMessage: Sendable {
    var from: EmailAddress
    var to: [EmailAddress] = []
    var cc: [EmailAddress] = []
    var bcc: [EmailAddress] = []
    var subject: String = ""
    var textBody: String = ""
    var htmlBody: String?
    var inReplyTo: String?
    var references: String?
    var attachments: [OutgoingAttachment] = []
    var inlineImages: [InlineImage] = []
}

/// Builds RFC 5322 / MIME messages suitable for `users.messages.send` (raw).
enum MIMEBuilder {
    static func build(_ m: OutgoingMessage, date: Date = Date(), boundarySeed: String = UUID().uuidString) -> Data {
        let seed = boundarySeed.replacingOccurrences(of: "-", with: "")
        let mixed = "mixed_\(seed)"
        let alt = "alt_\(seed)"
        let related = "rel_\(seed)"
        var out = ""

        func header(_ name: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            out += "\(name): \(value)\r\n"
        }

        header("From", formatAddress(m.from))
        header("To", m.to.map(formatAddress).joined(separator: ", "))
        header("Cc", m.cc.map(formatAddress).joined(separator: ", "))
        header("Bcc", m.bcc.map(formatAddress).joined(separator: ", "))
        header("Subject", encodeHeaderWord(m.subject))
        header("Date", rfc2822(date))
        header("In-Reply-To", m.inReplyTo)
        header("References", m.references)
        out += "MIME-Version: 1.0\r\n"

        var content = alternativePart(text: m.textBody, html: m.htmlBody, boundary: alt)
        if !m.inlineImages.isEmpty {
            // multipart/related keeps the images with the HTML that shows them.
            var r = "Content-Type: multipart/related; boundary=\"\(related)\"\r\n\r\n"
            r += "--\(related)\r\n" + content
            for image in m.inlineImages {
                let fname = quotedFilename(image.filename)
                r += "\r\n--\(related)\r\n"
                r += "Content-Type: \(image.mimeType); name=\(fname)\r\n"
                r += "Content-Disposition: inline; filename=\(fname)\r\n"
                r += "Content-ID: <\(image.contentID)>\r\n"
                r += "Content-Transfer-Encoding: base64\r\n\r\n"
                r += wrappedBase64(image.data)
            }
            r += "\r\n--\(related)--\r\n"
            content = r
        }
        if m.attachments.isEmpty {
            out += content
        } else {
            out += "Content-Type: multipart/mixed; boundary=\"\(mixed)\"\r\n\r\n"
            out += "--\(mixed)\r\n"
            out += content
            for a in m.attachments {
                out += "\r\n--\(mixed)\r\n"
                let fname = quotedFilename(a.filename)
                out += "Content-Type: \(a.mimeType); name=\(fname)\r\n"
                out += "Content-Disposition: attachment; filename=\(fname)\r\n"
                out += "Content-Transfer-Encoding: base64\r\n\r\n"
                out += wrappedBase64(a.data)
            }
            out += "\r\n--\(mixed)--\r\n"
        }
        return Data(out.utf8)
    }

    private static func alternativePart(text: String, html: String?, boundary: String) -> String {
        func textPart(_ type: String, _ body: String) -> String {
            "Content-Type: \(type); charset=\"UTF-8\"\r\nContent-Transfer-Encoding: base64\r\n\r\n" + wrappedBase64(Data(body.utf8))
        }
        guard let html else { return textPart("text/plain", text) }
        var s = "Content-Type: multipart/alternative; boundary=\"\(boundary)\"\r\n\r\n"
        s += "--\(boundary)\r\n" + textPart("text/plain", text)
        s += "\r\n--\(boundary)\r\n" + textPart("text/html", html)
        s += "\r\n--\(boundary)--\r\n"
        return s
    }

    static func wrappedBase64(_ data: Data) -> String {
        data.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]) + "\r\n"
    }

    static func isASCII(_ s: String) -> Bool { s.unicodeScalars.allSatisfy { $0.isASCII } }

    /// RFC 2047 encoded-word for non-ASCII header text.
    static func encodeHeaderWord(_ s: String) -> String {
        if isASCII(s) { return s }
        return "=?UTF-8?B?\(Data(s.utf8).base64EncodedString())?="
    }

    static func formatAddress(_ a: EmailAddress) -> String {
        guard !a.name.isEmpty else { return a.email }
        if isASCII(a.name) {
            let needsQuote = a.name.rangeOfCharacter(from: CharacterSet(charactersIn: ",;:<>@()[]\\\".")) != nil
            let name = needsQuote ? "\"\(a.name.replacingOccurrences(of: "\"", with: "\\\""))\"" : a.name
            return "\(name) <\(a.email)>"
        }
        return "\(encodeHeaderWord(a.name)) <\(a.email)>"
    }

    private static func quotedFilename(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "\"", with: "'")
        return "\"\(encodeHeaderWord(cleaned))\""
    }

    static func rfc2822(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return f.string(from: date)
    }
}
