import Foundation
import os

/// Gmail API quota costs (developers.google.com/gmail/api/reference/quota) and a rolling
/// per-minute meter, logged under subsystem com.gnative.mail, category "api".
enum GmailQuota {
    static let log = Logger(subsystem: "com.gnative.mail", category: "api")

    /// Units for one Gmail request. Pub/Sub and OAuth requests aren't Gmail quota and cost 0.
    static func units(method: String, path: String) -> Int {
        guard path.contains("/gmail/v1/users/") else { return 0 }
        let p = path.split(separator: "?").first.map(String.init) ?? path
        let m = method.uppercased()
        if p.hasSuffix("/messages/batchModify") || p.hasSuffix("/messages/batchDelete") { return 50 }
        if p.hasSuffix("/messages/send") { return 100 }
        if p.hasSuffix("/watch") { return 100 }
        if p.hasSuffix("/stop") { return 50 }
        if p.contains("/history") { return 2 }
        if p.hasSuffix("/profile") { return 1 }
        if p.contains("/attachments/") { return 5 }
        if p.contains("/drafts") { return m == "GET" ? 5 : 15 }
        if p.contains("/labels") { return m == "GET" ? 1 : 5 }
        if p.contains("/settings/") { return m == "GET" ? 1 : 5 }
        if p.contains("/messages") { return m == "POST" && p.hasSuffix("/modify") ? 5 : 5 }
        return 5
    }

    /// "GET /gmail/v1/users/me/messages/:id" — IDs removed so logs carry no message identifiers.
    static func endpoint(method: String, path: String) -> String {
        let p = path.split(separator: "?").first.map(String.init) ?? path
        let parts = p.split(separator: "/").map { seg -> String in
            let s = String(seg)
            return (s.count >= 12 && s.allSatisfy { $0.isHexDigit }) || s.count > 24 ? ":id" : s
        }
        return "\(method.uppercased()) /" + parts.joined(separator: "/")
    }
}

/// Rolling count of Gmail quota units spent in the last 60 seconds, per account.
actor QuotaMeter {
    private var events: [(Date, Int)] = []
    let account: String

    init(account: String) { self.account = account }

    @discardableResult
    func record(_ units: Int, what: String, priority: String) -> Int {
        guard units > 0 else { return total() }
        events.append((Date(), units))
        let sum = total()
        GmailQuota.log.info("[\(self.account, privacy: .private(mask: .hash))] \(what, privacy: .public) \(units) units (\(priority, privacy: .public)); last 60s: \(sum) units")
        return sum
    }

    func total() -> Int {
        let cutoff = Date().addingTimeInterval(-60)
        events.removeAll { $0.0 < cutoff }
        return events.reduce(0) { $0 + $1.1 }
    }
}
