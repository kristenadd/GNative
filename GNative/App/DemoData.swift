import Foundation

/// Sample accounts for `-demo` launches: exercises the UI with no Google account.
@MainActor
enum DemoData {
    static func makeAccounts() -> [Account] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("GNativeDemo-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return ["you@gmail.com", "work@example.com"].compactMap { email in
            try? Account(email: email, storePath: dir.appendingPathComponent("\(email).sqlite").path, offline: true)
        }
    }

    private static func label(_ id: String, _ name: String, system: Bool = false, color: String? = nil) -> GLabel {
        GLabel(id: id, name: name, type: system ? "system" : "user",
               color: color.map { GLabel.LabelColor(textColor: "#ffffff", backgroundColor: $0) })
    }

    static func populate(_ account: Account) async {
        let personal = account.id.hasPrefix("you")
        var labels = ["INBOX", "STARRED", "IMPORTANT", "SENT", "DRAFT", "SPAM", "TRASH", "UNREAD"].map { label($0, $0, system: true) }
        let user: [(String, String, String?)] = personal
            ? [("Label_1", "INBOX/Family", "#16a766"), ("Label_2", "INBOX/Family/Kids", "#43d692"), ("Label_3", "INBOX/Receipts", "#ffad47"),
               ("Label_4", "Travel", "#4a86e8"), ("Label_5", "Projects/Home", nil), ("Label_6", "Projects/Garden", nil), ("Label_7", "Newsletters", "#a479e2")]
            : [("Label_11", "Work", "#e66550"), ("Label_12", "Work/Clients", nil), ("Label_13", "Work/Clients/Acme", nil), ("Label_14", "INBOX/Team", "#2da2bb")]
        labels += user.map { label($0.0, $0.1, color: $0.2) }
        await account.store.saveLabels(labels)

        let senders = personal
            ? [("Mom", "mom@example.net"), ("Alex Rivera", "alex@example.org"), ("Airline Co", "noreply@airline.example"),
               ("Shop", "orders@shop.example"), ("Sam Lee", "sam@example.com"), ("Weekly Digest", "digest@news.example")]
            : [("Priya Patel", "priya@example.com"), ("Acme Support", "support@acme.example"), ("Jordan Kim", "jordan@example.com"), ("CI Bot", "ci@example.com")]
        let subjects = ["Dinner on Sunday?", "Photos from the trip", "Your boarding pass", "Order #48213 shipped", "Quick question",
                        "This week’s highlights", "Re: Project timeline", "Invoice for November", "Lunch tomorrow", "Weekend plans",
                        "Build #1123 passed", "Meeting notes", "Kids’ school recital", "Receipt from Shop"]
        let userIDs = user.map(\.0)
        var msgs: [MessageSummary] = []
        let now = Date()
        for i in 0..<80 {
            let s = senders[i % senders.count]
            var lbls: Set<String> = []
            switch i % 7 {
            case 0, 1, 2: lbls.insert("INBOX")
            case 3: lbls.formUnion(["INBOX", userIDs[i % userIDs.count]])
            case 4: lbls.insert(userIDs[(i / 7) % userIDs.count])
            case 5: lbls.insert("SENT")
            default: lbls.insert(i % 2 == 0 ? "INBOX" : "TRASH")
            }
            if i % 3 == 0 { lbls.insert("UNREAD") }
            if i % 9 == 0 { lbls.insert("STARRED") }
            let id = String(format: "%016x", 0x18c0000000 + i * 7919 + (personal ? 0 : 1_000_000))
            msgs.append(MessageSummary(
                accountID: account.id, messageID: id, threadID: id,
                date: now.addingTimeInterval(Double(-i) * 3600 * 5.3),
                from: EmailAddress(name: s.0, email: s.1),
                to: account.id, cc: "", subject: subjects[i % subjects.count],
                snippet: "This is a sample message used to preview GNative’s layout. It has a couple of sentences so the preview wraps onto two lines.",
                labelIDs: lbls, hasAttachment: i % 5 == 0, rfcMessageID: "<\(id)@demo>", references: "", size: 2048))
            await account.store.saveBody(MessageBody(
                html: "<p>Hi,</p><p>This is <b>sample message \(i)</b> from \(s.0). GNative renders HTML mail in a sandboxed web view with scripts disabled.</p><p>Cheers,<br>\(s.0)</p>",
                text: nil,
                attachments: i % 5 == 0 ? [AttachmentInfo(partId: "1", filename: "document-\(i).pdf", mimeType: "application/pdf", size: 182_000, attachmentId: nil, inlineData: nil, contentId: nil, isInline: false)] : [],
                headers: []), id: id)
        }
        if personal {
            // Examples for event suggestions and the Copy Code banner.
            let extras: [(String, String, String, String, String)] = [
                ("Coach Dana", "dana@example.org", "Spring soccer schedule",
                 "Hi families! Here are the dates for the spring season…",
                 "<p>Hi families!</p><p>Here are the dates for the spring season:</p><ul><li>First practice: Friday, January 8, 5:30–7:00 PM at Lions Park</li><li>Picture day: Saturday, January 16 (arrive by 8:45 AM)</li><li>Tournament in Austin: February 12–14</li></ul><p>Registration fees are due by January 4.</p><p>Thanks!<br>Dana</p>"),
                ("Example Bank", "security@bank.example", "Your sign-in code",
                 "Your verification code is 482 913. It expires in 10 minutes.",
                 "<p>Your verification code is <b>482 913</b>.</p><p>It expires in 10 minutes. If you didn’t try to sign in, you can ignore this email.</p>"),
            ]
            for (n, e) in extras.enumerated() {
                let id = String(format: "%016x", 0x18c0f00000 + n)
                msgs.append(MessageSummary(
                    accountID: account.id, messageID: id, threadID: id,
                    date: now.addingTimeInterval(Double(n + 1) * 60),
                    from: EmailAddress(name: e.0, email: e.1), to: account.id, cc: "", subject: e.2, snippet: e.3,
                    labelIDs: ["INBOX", "UNREAD"], hasAttachment: false, rfcMessageID: "<\(id)@demo>", references: "", size: 2048))
                await account.store.saveBody(MessageBody(html: e.4, text: nil, attachments: [], headers: []), id: id)
            }
        }
        await account.store.upsert(msgs)
        await account.store.saveLabels(await account.store.labelsWithLocalCounts())
        account.sendAs = [GSendAs(sendAsEmail: account.id, displayName: personal ? "Demo User" : "Demo Worker", signature: "Sent from <b>GNative</b>", isPrimary: true, isDefault: true)]
        account.lastSync = Date()
    }
}
