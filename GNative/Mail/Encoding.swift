import Foundation

extension Data {
    /// Decodes base64url (RFC 4648 §5), tolerating missing padding.
    init?(base64URLEncoded string: String) {
        var s = string.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = s.count % 4
        if remainder > 0 { s += String(repeating: "=", count: 4 - remainder) }
        self.init(base64Encoded: s, options: .ignoreUnknownCharacters)
    }

    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

enum Charset {
    static func encoding(for name: String?) -> String.Encoding {
        guard let raw = name?.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")).lowercased(),
              !raw.isEmpty else { return .utf8 }
        if raw == "utf-8" || raw == "utf8" { return .utf8 }
        if raw == "us-ascii" || raw == "ascii" { return .utf8 } // ASCII is a UTF-8 subset; avoids failures on stray 8-bit bytes
        let cf = CFStringConvertIANACharSetNameToEncoding(raw as CFString)
        if cf == kCFStringEncodingInvalidId { return .utf8 }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }

    static func decode(_ data: Data, charset: String?) -> String {
        let enc = encoding(for: charset)
        if let s = String(data: data, encoding: enc) { return s }
        if enc != .utf8, let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: .windowsCP1252) { return s }
        return String(decoding: data, as: UTF8.self)
    }
}

enum MIMEHeader {
    /// Returns the value of a parameter such as `charset` from a header like
    /// `text/html; charset="utf-8"`.
    static func parameter(_ name: String, in header: String?) -> String? {
        guard let header else { return nil }
        for piece in header.split(separator: ";").dropFirst() {
            let kv = piece.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard kv.count == 2, kv[0].lowercased() == name.lowercased() else { continue }
            return kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return nil
    }

    static func value(_ header: String?) -> String? {
        header?.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
    }
}

enum HTMLEntities {
    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
        "#39": "'", "hellip": "…", "mdash": "—", "ndash": "–", "rsquo": "’", "lsquo": "‘",
        "rdquo": "”", "ldquo": "“", "copy": "©", "reg": "®", "trade": "™", "zwnj": "\u{200C}",
    ]

    /// Decodes entities found in Gmail snippets (named and numeric).
    static func decode(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        out.reserveCapacity(s.count)
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") {
                let entity = String(s[s.index(after: i)..<semi])
                if let rep = named[entity] {
                    out += rep; i = s.index(after: semi); continue
                }
                if entity.hasPrefix("#") {
                    let digits = entity.dropFirst()
                    let scalar: UInt32? = digits.hasPrefix("x") || digits.hasPrefix("X")
                        ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                    if let v = scalar, let u = Unicode.Scalar(v) {
                        out.unicodeScalars.append(u); i = s.index(after: semi); continue
                    }
                }
            }
            out.append(c)
            i = s.index(after: i)
        }
        return out
    }

    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for c in s {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.append(c)
            }
        }
        return out
    }

    /// Very small HTML → text conversion, used for signatures and quoting.
    static func plainText(fromHTML html: String) -> String {
        var s = html
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</(p|div|li|tr|h[1-6])>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?is)<(style|script)[^>]*>.*?</\\1>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        s = decode(s)
        s = s.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
