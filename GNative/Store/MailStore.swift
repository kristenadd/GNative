import Foundation

/// Local cache for one Gmail account. Every read the UI does hits this first,
/// which is what makes the app feel instant; the sync engine keeps it fresh.
actor MailStore {
    let accountID: String
    private let db: SQLiteDB

    static func directory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GNative", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    static func databaseURL(for accountID: String) -> URL {
        let safe = accountID.lowercased().replacingOccurrences(of: "[^a-z0-9@._-]", with: "_", options: .regularExpression)
        return directory().appendingPathComponent("\(safe).sqlite")
    }

    init(accountID: String, path: String? = nil) throws {
        self.accountID = accountID
        db = try SQLiteDB(path: path ?? Self.databaseURL(for: accountID).path)
        try db.exec("""
        CREATE TABLE IF NOT EXISTS labels (id TEXT PRIMARY KEY, json BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS messages (
            id TEXT PRIMARY KEY,
            thread_id TEXT NOT NULL,
            internal_date INTEGER NOT NULL,
            from_name TEXT NOT NULL,
            from_email TEXT NOT NULL,
            to_text TEXT NOT NULL,
            cc_text TEXT NOT NULL,
            subject TEXT NOT NULL,
            snippet TEXT NOT NULL,
            label_ids TEXT NOT NULL,
            has_attachment INTEGER NOT NULL,
            rfc_message_id TEXT NOT NULL,
            refs TEXT NOT NULL,
            size INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS messages_thread ON messages(thread_id);
        CREATE TABLE IF NOT EXISTS message_labels (
            label_id TEXT NOT NULL,
            internal_date INTEGER NOT NULL,
            message_id TEXT NOT NULL,
            PRIMARY KEY (label_id, internal_date, message_id)
        ) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS message_labels_msg ON message_labels(message_id);
        CREATE TABLE IF NOT EXISTS bodies (id TEXT PRIMARY KEY, json BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS kv (k TEXT PRIMARY KEY, v TEXT NOT NULL);
        """)
    }

    // MARK: Key/value

    func value(_ key: String) -> String? {
        var out: String?
        try? db.query("SELECT v FROM kv WHERE k = ?", [.text(key)]) { out = $0.string(0) }
        return out
    }

    func setValue(_ value: String?, for key: String) {
        if let value { try? db.run("INSERT OR REPLACE INTO kv (k, v) VALUES (?, ?)", [.text(key), .text(value)]) }
        else { try? db.run("DELETE FROM kv WHERE k = ?", [.text(key)]) }
    }

    // MARK: Labels

    func saveLabels(_ labels: [GLabel]) {
        let enc = JSONEncoder()
        try? db.transaction {
            try db.run("DELETE FROM labels")
            for l in labels {
                try db.run("INSERT INTO labels (id, json) VALUES (?, ?)", [.text(l.id), .blob((try? enc.encode(l)) ?? Data())])
            }
        }
    }

    func labels() -> [GLabel] {
        var out: [GLabel] = []
        let dec = JSONDecoder()
        try? db.query("SELECT json FROM labels") { row in
            if let d = row.data(0), let l = try? dec.decode(GLabel.self, from: d) { out.append(l) }
        }
        return out
    }

    // MARK: Messages

    private static let columns = "m.id, m.thread_id, m.internal_date, m.from_name, m.from_email, m.to_text, m.cc_text, m.subject, m.snippet, m.label_ids, m.has_attachment, m.rfc_message_id, m.refs, m.size"

    private func summary(_ r: SQLiteDB.Row) -> MessageSummary {
        MessageSummary(
            accountID: accountID,
            messageID: r.string(0),
            threadID: r.string(1),
            date: Date(timeIntervalSince1970: Double(r.int(2)) / 1000),
            from: EmailAddress(name: r.string(3), email: r.string(4)),
            to: r.string(5),
            cc: r.string(6),
            subject: r.string(7),
            snippet: r.string(8),
            labelIDs: Set(r.string(9).split(separator: " ").map(String.init)),
            hasAttachment: r.int(10) != 0,
            rfcMessageID: r.string(11),
            references: r.string(12),
            size: Int(r.int(13))
        )
    }

    private static func mailboxes(for labels: Set<String>) -> Set<String> {
        var boxes = labels
        if !labels.contains("SPAM"), !labels.contains("TRASH") { boxes.insert(MailboxID.allMail) }
        return boxes
    }

    private func writeLabelIndex(id: String, date: Int64, labels: Set<String>) throws {
        try db.run("DELETE FROM message_labels WHERE message_id = ?", [.text(id)])
        for l in Self.mailboxes(for: labels) {
            try db.run("INSERT OR IGNORE INTO message_labels (label_id, internal_date, message_id) VALUES (?, ?, ?)",
                       [.text(l), .int(date), .text(id)])
        }
    }

    func upsert(_ messages: [MessageSummary]) {
        guard !messages.isEmpty else { return }
        try? db.transaction {
            for m in messages {
                let date = Int64(m.date.timeIntervalSince1970 * 1000)
                try db.run("""
                INSERT OR REPLACE INTO messages (id, thread_id, internal_date, from_name, from_email, to_text, cc_text, subject, snippet, label_ids, has_attachment, rfc_message_id, refs, size)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [.text(m.messageID), .text(m.threadID), .int(date), .text(m.from.name), .text(m.from.email),
                      .text(m.to), .text(m.cc), .text(m.subject), .text(m.snippet),
                      .text(m.labelIDs.sorted().joined(separator: " ")), .int(m.hasAttachment ? 1 : 0),
                      .text(m.rfcMessageID), .text(m.references), .int(Int64(m.size))])
                try writeLabelIndex(id: m.messageID, date: date, labels: m.labelIDs)
            }
        }
    }

    /// Replaces the label set of existing messages. Returns the previous label sets.
    @discardableResult
    func setLabels(_ updates: [String: Set<String>]) -> [String: Set<String>] {
        var previous: [String: Set<String>] = [:]
        try? db.transaction {
            for (id, labels) in updates {
                var date: Int64?
                try db.query("SELECT internal_date, label_ids FROM messages WHERE id = ?", [.text(id)]) { r in
                    date = r.int(0)
                    previous[id] = Set(r.string(1).split(separator: " ").map(String.init))
                }
                guard let date else { continue }
                try db.run("UPDATE messages SET label_ids = ? WHERE id = ?", [.text(labels.sorted().joined(separator: " ")), .text(id)])
                try writeLabelIndex(id: id, date: date, labels: labels)
            }
        }
        return previous
    }

    /// Applies an add/remove delta and returns the previous label sets (for rollback).
    func modify(ids: [String], add: [String], remove: [String]) -> [String: Set<String>] {
        let current = labelSets(ids: ids)
        var updates: [String: Set<String>] = [:]
        for (id, labels) in current {
            updates[id] = labels.union(add).subtracting(remove)
        }
        return setLabels(updates)
    }

    func labelSets(ids: [String]) -> [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        for chunk in ids.chunked(400) {
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            try? db.query("SELECT id, label_ids FROM messages WHERE id IN (\(placeholders))", chunk.map { .text($0) }) { r in
                out[r.string(0)] = Set(r.string(1).split(separator: " ").map(String.init))
            }
        }
        return out
    }

    func delete(ids: [String]) {
        guard !ids.isEmpty else { return }
        try? db.transaction {
            for id in ids {
                try db.run("DELETE FROM messages WHERE id = ?", [.text(id)])
                try db.run("DELETE FROM message_labels WHERE message_id = ?", [.text(id)])
                try db.run("DELETE FROM bodies WHERE id = ?", [.text(id)])
            }
        }
    }

    func existingIDs(among ids: [String]) -> Set<String> {
        Set(labelSets(ids: ids).keys)
    }

    func messages(inMailbox label: String, limit: Int, before: Date? = nil) -> [MessageSummary] {
        var out: [MessageSummary] = []
        out.reserveCapacity(limit)
        let beforeMs = before.map { Int64($0.timeIntervalSince1970 * 1000) } ?? Int64.max
        try? db.query("""
        SELECT \(Self.columns) FROM message_labels ml JOIN messages m ON m.id = ml.message_id
        WHERE ml.label_id = ? AND ml.internal_date < ?
        ORDER BY ml.internal_date DESC LIMIT ?
        """, [.text(label), .int(beforeMs), .int(Int64(limit))]) { out.append(summary($0)) }
        return out
    }

    /// IDs in a mailbox within a date window, used to reconcile a fresh page from the server.
    func ids(inMailbox label: String, from: Date, to: Date) -> [String] {
        var out: [String] = []
        try? db.query("SELECT message_id FROM message_labels WHERE label_id = ? AND internal_date >= ? AND internal_date <= ?",
                      [.text(label), .int(Int64(from.timeIntervalSince1970 * 1000)), .int(Int64(to.timeIntervalSince1970 * 1000))]) {
            out.append($0.string(0))
        }
        return out
    }

    func messages(ids: [String]) -> [MessageSummary] {
        var out: [String: MessageSummary] = [:]
        for chunk in ids.chunked(400) {
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            try? db.query("SELECT \(Self.columns) FROM messages m WHERE m.id IN (\(placeholders))", chunk.map { .text($0) }) {
                let s = summary($0)
                out[s.messageID] = s
            }
        }
        return ids.compactMap { out[$0] }
    }

    func thread(_ threadID: String) -> [MessageSummary] {
        var out: [MessageSummary] = []
        try? db.query("SELECT \(Self.columns) FROM messages m WHERE m.thread_id = ? ORDER BY m.internal_date ASC", [.text(threadID)]) {
            out.append(summary($0))
        }
        return out
    }

    /// Instant local search over cached headers while the server search runs.
    func searchLocal(_ text: String, label: String?, limit: Int = 200) -> [MessageSummary] {
        let terms = text.split(separator: " ").map { "%\($0)%" }
        guard !terms.isEmpty else { return [] }
        var clauses: [String] = []
        var values: [SQLValue] = []
        for t in terms {
            clauses.append("(m.subject LIKE ? OR m.from_name LIKE ? OR m.from_email LIKE ? OR m.snippet LIKE ? OR m.to_text LIKE ?)")
            values += Array(repeating: .text(t), count: 5)
        }
        var sql = "SELECT \(Self.columns) FROM messages m"
        if let label {
            sql += " JOIN message_labels ml ON ml.message_id = m.id AND ml.label_id = ?"
            values.insert(.text(label), at: 0)
        }
        sql += " WHERE " + clauses.joined(separator: " AND ") + " ORDER BY m.internal_date DESC LIMIT \(limit)"
        var out: [MessageSummary] = []
        try? db.query(sql, values) { out.append(summary($0)) }
        return out
    }

    /// Distinct correspondents for address autocomplete.
    func recentAddresses(limit: Int = 2000) -> [EmailAddress] {
        var out: [EmailAddress] = []
        try? db.query("""
        SELECT from_name, from_email, MAX(internal_date) d FROM messages
        WHERE from_email != '' GROUP BY lower(from_email) ORDER BY d DESC LIMIT ?
        """, [.int(Int64(limit))]) { out.append(EmailAddress(name: $0.string(0), email: $0.string(1))) }
        return out
    }

    /// Recomputes label counts from the cache (used in offline/demo mode).
    func labelsWithLocalCounts() -> [GLabel] {
        var totals: [String: Int] = [:]
        var unread: [String: Int] = [:]
        try? db.query("""
        SELECT ml.label_id, COUNT(*), SUM(CASE WHEN m.label_ids LIKE '%UNREAD%' THEN 1 ELSE 0 END)
        FROM message_labels ml JOIN messages m ON m.id = ml.message_id GROUP BY ml.label_id
        """) { r in
            totals[r.string(0)] = Int(r.int(1))
            unread[r.string(0)] = Int(r.int(2))
        }
        return labels().map { l in
            var l = l
            l.messagesTotal = totals[l.id] ?? 0
            l.messagesUnread = unread[l.id] ?? 0
            return l
        }
    }

    func count(inMailbox label: String) -> Int {
        var n = 0
        try? db.query("SELECT COUNT(*) FROM message_labels WHERE label_id = ?", [.text(label)]) { n = Int($0.int(0)) }
        return n
    }

    // MARK: Bodies

    func body(_ id: String) -> MessageBody? {
        var out: MessageBody?
        try? db.query("SELECT json FROM bodies WHERE id = ?", [.text(id)]) { r in
            if let d = r.data(0) { out = try? JSONDecoder().decode(MessageBody.self, from: d) }
        }
        return out
    }

    func saveBody(_ body: MessageBody, id: String) {
        guard let data = try? JSONEncoder().encode(body) else { return }
        try? db.run("INSERT OR REPLACE INTO bodies (id, json) VALUES (?, ?)", [.text(id), .blob(data)])
    }

    func hasBody(_ id: String) -> Bool {
        var found = false
        try? db.query("SELECT 1 FROM bodies WHERE id = ?", [.text(id)]) { _ in found = true }
        return found
    }

    func wipe() {
        try? db.exec("DELETE FROM messages; DELETE FROM message_labels; DELETE FROM bodies; DELETE FROM labels; DELETE FROM kv;")
    }
}
