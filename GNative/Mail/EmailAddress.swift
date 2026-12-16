import Foundation

struct EmailAddress: Hashable, Codable, Sendable {
    var name: String
    var email: String

    var display: String { name.isEmpty ? email : name }

    /// Initials for avatar bubbles.
    var initials: String {
        let source = name.isEmpty ? email : name
        let words = source.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "_" || $0 == "@" })
        let letters = words.prefix(2).compactMap { $0.first }.map { String($0).uppercased() }
        return letters.joined()
    }
}

enum AddressParser {
    /// Parses an RFC 5322-ish address list: `"Doe, Jane" <jane@x.com>, bob@y.com`.
    static func parseList(_ input: String) -> [EmailAddress] {
        var results: [EmailAddress] = []
        var current = ""
        var inQuotes = false
        var angleDepth = 0
        var escaped = false
        for ch in input {
            if escaped { current.append(ch); escaped = false; continue }
            switch ch {
            case "\\" where inQuotes: escaped = true; current.append(ch)
            case "\"": inQuotes.toggle(); current.append(ch)
            case "<" where !inQuotes: angleDepth += 1; current.append(ch)
            case ">" where !inQuotes: angleDepth = max(0, angleDepth - 1); current.append(ch)
            case ",", ";":
                if inQuotes || angleDepth > 0 { current.append(ch) } else {
                    if let a = parse(current) { results.append(a) }
                    current = ""
                }
            default: current.append(ch)
            }
        }
        if let a = parse(current) { results.append(a) }
        return results
    }

    static func parse(_ raw: String) -> EmailAddress? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if let lt = s.lastIndex(of: "<"), let gt = s.lastIndex(of: ">"), lt < gt {
            let email = String(s[s.index(after: lt)..<gt]).trimmingCharacters(in: .whitespaces)
            var name = String(s[..<lt]).trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("\""), name.hasSuffix("\""), name.count >= 2 {
                name = String(name.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
            }
            return EmailAddress(name: name, email: email)
        }
        let email = s.trimmingCharacters(in: CharacterSet(charactersIn: "<>\" "))
        guard email.contains("@") || !email.isEmpty else { return nil }
        return EmailAddress(name: "", email: email)
    }
}
