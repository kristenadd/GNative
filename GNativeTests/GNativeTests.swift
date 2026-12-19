import AppKit
import XCTest
@testable import GNative

final class MailboxTreeTests: XCTestCase {
    private func label(_ id: String, _ name: String, system: Bool = false, unread: Int = 0) -> GLabel {
        GLabel(id: id, name: name, type: system ? "system" : "user", messagesUnread: unread)
    }

    func testInboxChildrenNestUnderInbox() {
        let labels = [
            label("INBOX", "INBOX", system: true, unread: 3),
            label("SENT", "SENT", system: true),
            label("L1", "INBOX/Family", unread: 2),
            label("L2", "INBOX/Family/Kids"),
            label("L3", "Inbox/Receipts"),
            label("L4", "Work"),
            label("L5", "Work/Projects/Apollo"),
        ]
        let tree = MailboxTreeBuilder.build(labels: labels, accountID: "a@x.com")
        let inbox = tree.system.first { $0.labelID == "INBOX" }!
        XCTAssertEqual(inbox.unread, 3)
        XCTAssertEqual(inbox.children.map(\.name), ["Family", "Receipts"])
        let family = inbox.children[0]
        XCTAssertEqual(family.labelID, "L1")
        XCTAssertEqual(family.path, "INBOX/Family")
        XCTAssertEqual(family.unread, 2)
        XCTAssertEqual(family.children.map(\.labelID), ["L2"])

        XCTAssertEqual(tree.user.map(\.name), ["Work"])
        let work = tree.user[0]
        XCTAssertEqual(work.labelID, "L4")
        // "Work/Projects" isn't a label itself: it's a placeholder you can't select.
        let projects = work.children[0]
        XCTAssertEqual(projects.name, "Projects")
        XCTAssertNil(projects.labelID)
        XCTAssertFalse(projects.isSelectable)
        XCTAssertEqual(projects.children[0].labelID, "L5")
        XCTAssertEqual(projects.children[0].path, "Work/Projects/Apollo")
    }

    func testSystemOrderAndHiddenImportant() {
        let tree = MailboxTreeBuilder.build(labels: [], accountID: "a")
        XCTAssertEqual(tree.system.map(\.labelID), ["INBOX", "STARRED", "DRAFT", "SENT", "ALL", "SPAM", "TRASH"])
        let withImportant = MailboxTreeBuilder.build(labels: [], accountID: "a", hideImportant: false)
        XCTAssertTrue(withImportant.system.contains { $0.labelID == "IMPORTANT" })
    }

    func testNodeIDsMatchMailboxRefs() {
        let tree = MailboxTreeBuilder.build(labels: [label("L1", "INBOX/Family")], accountID: "a@x.com")
        let family = tree.system[0].children[0]
        XCTAssertEqual(family.id, MailboxRef(accountID: "a@x.com", labelID: "L1").stringValue)
    }

    func testLabelName() {
        XCTAssertEqual(MailboxTreeBuilder.labelName(parentPath: "INBOX", name: "Family"), "INBOX/Family")
        XCTAssertEqual(MailboxTreeBuilder.labelName(parentPath: nil, name: "Travel"), "Travel")
    }
}

final class MoveRulesTests: XCTestCase {
    func testInboxToFolderMoves() {
        XCTAssertEqual(MoveRules.change(from: "INBOX", to: "L1"), .init(add: ["L1"], remove: ["INBOX"]))
    }

    func testFolderToFolderMoves() {
        XCTAssertEqual(MoveRules.change(from: "L1", to: "L2"), .init(add: ["L2"], remove: ["L1"]))
    }

    func testOptionDragCopies() {
        XCTAssertEqual(MoveRules.change(from: "INBOX", to: "L1", copy: true), .init(add: ["L1"], remove: []))
    }

    func testArchive() {
        XCTAssertEqual(MoveRules.change(from: "INBOX", to: MailboxID.allMail), .init(add: [], remove: ["INBOX"]))
        XCTAssertEqual(MoveRules.change(from: "L1", to: MailboxID.allMail), .init(add: [], remove: ["L1"]))
    }

    func testTrashAndSpam() {
        XCTAssertEqual(MoveRules.change(from: "INBOX", to: "TRASH"), .init(add: ["TRASH"], remove: ["INBOX"]))
        XCTAssertEqual(MoveRules.change(from: "INBOX", to: "SPAM"), .init(add: ["SPAM"], remove: ["INBOX"]))
        XCTAssertEqual(MoveRules.change(from: "TRASH", to: "INBOX"), .init(add: ["INBOX"], remove: ["TRASH"]))
    }

    func testStarIsAdditiveAndSentIsNotADropTarget() {
        XCTAssertEqual(MoveRules.change(from: "INBOX", to: "STARRED"), .init(add: ["STARRED"], remove: []))
        XCTAssertNil(MoveRules.change(from: "INBOX", to: "SENT"))
        XCTAssertNil(MoveRules.change(from: "INBOX", to: "INBOX"))
    }

    func testFromSearchResultsOnlyAdds() {
        XCTAssertEqual(MoveRules.change(from: nil, to: "L1"), .init(add: ["L1"], remove: []))
    }
}

final class MailFormatTests: XCTestCase {
    func testAddressParsing() {
        let list = AddressParser.parseList("\"Doe, Jane\" <jane@x.com>, bob@y.com; Zoë <zoe@z.com>")
        XCTAssertEqual(list, [
            EmailAddress(name: "Doe, Jane", email: "jane@x.com"),
            EmailAddress(name: "", email: "bob@y.com"),
            EmailAddress(name: "Zoë", email: "zoe@z.com"),
        ])
        XCTAssertEqual(list[0].initials, "DJ")
    }

    func testBase64URL() {
        let data = Data([0xfb, 0xff, 0xfe, 0x01])
        let s = data.base64URLEncodedString()
        XCTAssertFalse(s.contains("+") || s.contains("/") || s.contains("="))
        XCTAssertEqual(Data(base64URLEncoded: s), data)
    }

    func testEntities() {
        XCTAssertEqual(HTMLEntities.decode("Tom &amp; Jerry&#39;s &lt;b&gt; &#x41;"), "Tom & Jerry's <b> A")
        XCTAssertEqual(HTMLEntities.plainText(fromHTML: "<p>Hi<br>there</p><style>x{}</style>"), "Hi\nthere")
    }

    func testMIMEBuild() throws {
        var m = OutgoingMessage(from: EmailAddress(name: "Zoë", email: "z@x.com"))
        m.to = [EmailAddress(name: "Bob", email: "b@y.com")]
        m.bcc = [EmailAddress(name: "", email: "secret@y.com")]
        m.subject = "Héllo"
        m.textBody = "Body"
        m.htmlBody = "<p>Body</p>"
        m.inReplyTo = "<abc@mail>"
        m.attachments = [OutgoingAttachment(filename: "a.txt", mimeType: "text/plain", data: Data("hi".utf8))]
        let raw = String(decoding: MIMEBuilder.build(m, boundarySeed: "SEED"), as: UTF8.self)
        XCTAssertTrue(raw.contains("From: =?UTF-8?B?"))
        XCTAssertTrue(raw.contains("To: Bob <b@y.com>\r\n"))
        XCTAssertTrue(raw.contains("Bcc: secret@y.com\r\n"))
        XCTAssertTrue(raw.contains("Subject: =?UTF-8?B?\(Data("Héllo".utf8).base64EncodedString())?="))
        XCTAssertTrue(raw.contains("In-Reply-To: <abc@mail>"))
        XCTAssertTrue(raw.contains("multipart/mixed; boundary=\"mixed_SEED\""))
        XCTAssertTrue(raw.contains("multipart/alternative; boundary=\"alt_SEED\""))
        XCTAssertTrue(raw.contains("filename=\"a.txt\""))
        XCTAssertTrue(raw.hasSuffix("--mixed_SEED--\r\n"))
    }

    func testInlineImagesUseMultipartRelated() {
        let image = InlineImage(filename: "cat.png", mimeType: "image/png", data: Data([1, 2, 3]),
                                pixelWidth: 1000, pixelHeight: 500, displayWidth: 640)
        var draft = ComposeDraft(accountID: "a@x.com", fromEmail: "a@x.com")
        draft.to = "b@y.com"
        draft.body = "Look:\n\(ComposeDraft.imageMarker)\nNice"
        draft.inlineImages = [image]
        draft.attachments = [OutgoingAttachment(filename: "a.txt", mimeType: "text/plain", data: Data("hi".utf8))]
        let message = draft.outgoing(from: EmailAddress(name: "", email: "a@x.com"), signatureHTML: nil)
        XCTAssertEqual(message.textBody, "Look:\n[image: cat.png]\nNice")
        XCTAssertTrue(message.htmlBody?.contains("<img src=\"cid:\(image.contentID)\" width=\"640\"") ?? false)
        XCTAssertEqual(image.displayHeight, 320)

        let raw = String(decoding: MIMEBuilder.build(message, boundarySeed: "SEED"), as: UTF8.self)
        XCTAssertTrue(raw.contains("multipart/mixed; boundary=\"mixed_SEED\""))
        XCTAssertTrue(raw.contains("multipart/related; boundary=\"rel_SEED\""))
        XCTAssertTrue(raw.contains("Content-ID: <\(image.contentID)>"))
        XCTAssertTrue(raw.contains("Content-Disposition: inline; filename=\"cat.png\""))
        // Related part (text + image) comes before the attachment.
        XCTAssertLessThan(raw.range(of: "rel_SEED--")!.lowerBound, raw.range(of: "filename=\"a.txt\"")!.lowerBound)
    }

    func testImageResizerScalesToSize() throws {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2000, pixelsHigh: 1000, bitsPerSample: 8,
                                   samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let jpeg = try XCTUnwrap(rep.representation(using: .jpeg, properties: [:]))
        let medium = try XCTUnwrap(ImageResizer.inlineImage(from: jpeg, filename: "photo.heic", size: .medium))
        XCTAssertEqual(medium.pixelWidth, 640)
        XCTAssertEqual(medium.pixelHeight, 320)
        XCTAssertEqual(medium.filename, "photo.jpg")
        XCTAssertEqual(medium.mimeType, "image/jpeg")
        let actual = try XCTUnwrap(ImageResizer.inlineImage(from: jpeg, filename: "photo.jpg", size: .actual))
        XCTAssertEqual(actual.data, jpeg)
        XCTAssertEqual(actual.displayWidth, 2000)
    }

    func testFilterQuery() {
        let f = GFilter(criteria: .init(from: "boss@x.com", subject: "weekly report", hasAttachment: true))
        XCTAssertEqual(f.searchQuery, "from:boss@x.com subject:(weekly report) has:attachment")
    }
}

final class BatchCodecTests: XCTestCase {
    func testDecodeResponse() {
        let body = """
        --batch_abc\r
        Content-Type: application/http\r
        Content-ID: <response-item-m1>\r
        \r
        HTTP/1.1 200 OK\r
        Content-Type: application/json; charset=UTF-8\r
        \r
        {"id": "m1", "threadId": "t1", "labelIds": ["INBOX"]}\r
        --batch_abc\r
        Content-Type: application/http\r
        Content-ID: <response-item-m2>\r
        \r
        HTTP/1.1 404 Not Found\r
        Content-Type: application/json\r
        \r
        {"error": {"code": 404}}\r
        --batch_abc--\r
        """
        let results = BatchCodec.decode(Data(body.utf8), boundary: "batch_abc")
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results[0].id, "m1")
        XCTAssertEqual(results[0].status, 200)
        let msg = try? JSONDecoder().decode(GMessage.self, from: results[0].body)
        XCTAssertEqual(msg?.labelIds, ["INBOX"])
        XCTAssertEqual(results[1].id, "m2")
        XCTAssertEqual(results[1].status, 404)
    }

    func testEncode() {
        let s = String(decoding: BatchCodec.encode([BatchItem(id: "x", path: "/gmail/v1/users/me/messages/x")], boundary: "B"), as: UTF8.self)
        XCTAssertTrue(s.contains("Content-ID: <item-x>"))
        XCTAssertTrue(s.contains("GET /gmail/v1/users/me/messages/x"))
        XCTAssertTrue(s.hasSuffix("--B--\r\n"))
    }
}

final class MessageParserTests: XCTestCase {
    func testParsesAlternativeAndAttachments() {
        func b64(_ s: String) -> String { Data(s.utf8).base64URLEncodedString() }
        let latin1 = Data("Café".data(using: .isoLatin1)!).base64URLEncodedString()
        let msg = GMessage(id: "m", threadId: "t", payload: GPart(
            mimeType: "multipart/mixed",
            headers: [GHeader(name: "Subject", value: "Hi")],
            parts: [
                GPart(partId: "0", mimeType: "multipart/alternative", parts: [
                    GPart(partId: "0.0", mimeType: "text/plain",
                          headers: [GHeader(name: "Content-Type", value: "text/plain; charset=\"ISO-8859-1\"")],
                          body: GBody(data: latin1)),
                    GPart(partId: "0.1", mimeType: "text/html",
                          headers: [GHeader(name: "Content-Type", value: "text/html; charset=utf-8")],
                          body: GBody(data: b64("<b>Hello</b><img src=\"cid:img1\">"))),
                ]),
                GPart(partId: "1", mimeType: "image/png", filename: "logo.png",
                      headers: [GHeader(name: "Content-ID", value: "<img1>"), GHeader(name: "Content-Disposition", value: "inline")],
                      body: GBody(attachmentId: "att1", size: 100)),
                GPart(partId: "2", mimeType: "application/pdf", filename: "doc.pdf",
                      headers: [GHeader(name: "Content-Disposition", value: "attachment; filename=doc.pdf")],
                      body: GBody(attachmentId: "att2", size: 5000)),
            ]))
        let body = MessageParser.parse(msg)
        XCTAssertEqual(body.text, "Café")
        XCTAssertEqual(body.html, "<b>Hello</b><img src=\"cid:img1\">")
        XCTAssertEqual(body.attachments.count, 2)
        XCTAssertEqual(body.visibleAttachments.map(\.filename), ["doc.pdf"])
        XCTAssertEqual(body.header("subject"), "Hi")
    }

    func testSummaryFromMetadata() {
        let msg = GMessage(id: "m", threadId: "t", labelIds: ["INBOX", "UNREAD"], snippet: "It&#39;s here",
                           internalDate: "1700000000000",
                           payload: GPart(mimeType: "multipart/mixed", headers: [
                               GHeader(name: "From", value: "\"Ann\" <ann@x.com>"),
                               GHeader(name: "Subject", value: "Report"),
                           ]))
        let s = MessageSummary.from(msg, accountID: "me@x.com")
        XCTAssertEqual(s.id, "me@x.com|m")
        XCTAssertEqual(s.from, EmailAddress(name: "Ann", email: "ann@x.com"))
        XCTAssertEqual(s.snippet, "It's here")
        XCTAssertTrue(s.isUnread)
        XCTAssertTrue(s.hasAttachment)
        XCTAssertEqual(s.date.timeIntervalSince1970, 1_700_000_000)
    }
}

final class MailStoreTests: XCTestCase {
    private func makeStore() throws -> MailStore {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("gnative-test-\(UUID().uuidString).sqlite").path
        return try MailStore(accountID: "me@x.com", path: path)
    }

    private func summary(_ id: String, _ labels: Set<String>, minutesAgo: Double) -> MessageSummary {
        MessageSummary(accountID: "me@x.com", messageID: id, threadID: id, date: Date().addingTimeInterval(-minutesAgo * 60),
                       from: EmailAddress(name: "Ann", email: "ann@x.com"), to: "", cc: "", subject: "Subject \(id)",
                       snippet: "snippet", labelIDs: labels, hasAttachment: false, rfcMessageID: "", references: "", size: 1)
    }

    func testMailboxQueriesAndModify() async throws {
        let store = try makeStore()
        await store.upsert([
            summary("a", ["INBOX", "UNREAD"], minutesAgo: 1),
            summary("b", ["INBOX"], minutesAgo: 2),
            summary("c", ["L1"], minutesAgo: 3),
            summary("d", ["TRASH"], minutesAgo: 4),
        ])
        var inbox = await store.messages(inMailbox: "INBOX", limit: 10).map(\.messageID)
        XCTAssertEqual(inbox, ["a", "b"])
        let all = await store.messages(inMailbox: MailboxID.allMail, limit: 10).map(\.messageID)
        XCTAssertEqual(all, ["a", "b", "c"], "All Mail excludes Trash")

        // Drag "a" from Inbox to L1.
        let previous = await store.modify(ids: ["a"], add: ["L1"], remove: ["INBOX"])
        inbox = await store.messages(inMailbox: "INBOX", limit: 10).map(\.messageID)
        XCTAssertEqual(inbox, ["b"])
        let l1 = await store.messages(inMailbox: "L1", limit: 10).map(\.messageID)
        XCTAssertEqual(l1, ["a", "c"])

        // Roll back (what happens if Gmail rejects the change).
        await store.setLabels(previous)
        inbox = await store.messages(inMailbox: "INBOX", limit: 10).map(\.messageID)
        XCTAssertEqual(inbox, ["a", "b"])
    }

    func testLocalSearchAndBodies() async throws {
        let store = try makeStore()
        var zebra = summary("b", ["INBOX"], minutesAgo: 2)
        zebra.subject = "Zebra crossing"
        await store.upsert([summary("a", ["INBOX"], minutesAgo: 1), zebra])
        let hits = await store.searchLocal("zebra cross", label: nil).map(\.messageID)
        XCTAssertEqual(hits, ["b"])
        let scoped = await store.searchLocal("zebra", label: "SPAM")
        XCTAssertTrue(scoped.isEmpty)
        await store.saveBody(MessageBody(html: "<p>x</p>", text: nil, attachments: [], headers: []), id: "a")
        let body = await store.body("a")
        XCTAssertEqual(body?.html, "<p>x</p>")
        await store.delete(ids: ["a"])
        let none = await store.body("a")
        XCTAssertNil(none)
    }
}

final class QuotaTests: XCTestCase {
    func testRateGatePacesBursts() {
        let now = Date(timeIntervalSince1970: 1000)
        var next = Date.distantPast
        // A 125-unit batch fits in the burst allowance and goes at once.
        XCTAssertEqual(RateGate.reserve(units: 125, now: now, nextFree: &next), now)
        // Small requests still fit right after it.
        XCTAssertEqual(RateGate.reserve(units: 5, now: now, nextFree: &next), now)
        // Another big batch waits until the average is back under 100 units/s.
        let start = RateGate.reserve(units: 125, now: now, nextFree: &next)
        XCTAssertEqual(start.timeIntervalSince(now), 1.05, accuracy: 0.001)
        // After a quiet spell the allowance is full again.
        let later = now.addingTimeInterval(60)
        XCTAssertEqual(RateGate.reserve(units: 125, now: later, nextFree: &next), later)
    }

    func testAffectedLabelsForMarkRead() {
        // Read state changes every label's unread count on that message.
        let affected = SyncEngine.affectedLabels(add: [], remove: ["UNREAD"], messageLabels: [["INBOX", "UNREAD", "Label_5"]])
        XCTAssertEqual(affected, ["INBOX", "Label_5"])
    }

    func testAffectedLabelsForArchiveAndMove() {
        XCTAssertEqual(SyncEngine.affectedLabels(add: [], remove: ["INBOX"], messageLabels: [["INBOX", "Label_5"]]), ["INBOX"])
        XCTAssertEqual(SyncEngine.affectedLabels(add: ["Label_9"], remove: ["INBOX"], messageLabels: [["INBOX"]]), ["INBOX", "Label_9"])
    }

    func testAffectedLabelsForTrash() {
        let affected = SyncEngine.affectedLabels(add: ["TRASH"], remove: [], messageLabels: [["INBOX", "Label_2"], ["Label_3"]])
        XCTAssertEqual(affected, ["TRASH", "INBOX", "Label_2", "Label_3"])
    }

    func testRateLimitDetection() {
        let quota = #"{"error":{"code":403,"message":"Quota exceeded for quota metric 'Total Query Cost' and limit 'Units per minute per user'","errors":[{"reason":"rateLimitExceeded"}]}}"#
        XCTAssertTrue(APIError.isRateLimit(status: 403, body: quota))
        XCTAssertTrue(APIError.isRateLimit(status: 429, body: ""))
        XCTAssertFalse(APIError.isRateLimit(status: 403, body: #"{"error":{"code":403,"message":"Request had insufficient authentication scopes."}}"#))
        XCTAssertFalse(APIError.isRateLimit(status: 404, body: "quota exceeded"))
    }

    func testQuotaCosts() {
        XCTAssertEqual(GmailQuota.units(method: "POST", path: "/gmail/v1/users/me/messages/batchModify"), 50)
        XCTAssertEqual(GmailQuota.units(method: "GET", path: "/gmail/v1/users/me/labels/Label_1"), 1)
        XCTAssertEqual(GmailQuota.units(method: "GET", path: "/gmail/v1/users/me/history"), 2)
        XCTAssertEqual(GmailQuota.units(method: "PUT", path: "/v1/projects/p/topics/t"), 0)
        XCTAssertEqual(GmailQuota.endpoint(method: "get", path: "/gmail/v1/users/me/messages/18c0f2a9b7d3e1f0?format=full"), "GET /gmail/v1/users/me/messages/:id")
    }
}

@MainActor
final class CalendarContactsTests: XCTestCase {
    func testAllDayDraftUsesExclusiveEndDate() throws {
        let cal = Calendar.current
        let start = cal.date(from: DateComponents(year: 2026, month: 12, day: 24))!
        let end = cal.date(from: DateComponents(year: 2026, month: 12, day: 26))!
        var draft = EventDraft(calendarKey: "a|a", start: start, end: end, isAllDay: true)
        draft.title = "Holiday"
        let object = draft.apiObject(original: nil, includeRecurrence: true)
        let s = try XCTUnwrap(object["start"] as? [String: Any])
        let e = try XCTUnwrap(object["end"] as? [String: Any])
        XCTAssertEqual(s["date"] as? String, "2026-12-24")
        XCTAssertEqual(e["date"] as? String, "2026-12-27")
        XCTAssertTrue(s["dateTime"] is NSNull)
        XCTAssertEqual(object["recurrence"] as? [String], [])
    }

    func testEditingKeepsGuestResponsesAndAddsNewGuests() throws {
        let raw = """
        {"id":"e1","summary":"Sync","start":{"dateTime":"2026-12-18T10:00:00-06:00"},"end":{"dateTime":"2026-12-18T11:00:00-06:00"},
         "attendees":[{"email":"me@x.com","self":true,"responseStatus":"accepted"},
                      {"email":"a@y.com","responseStatus":"accepted"},{"email":"b@y.com","responseStatus":"declined"}]}
        """.data(using: .utf8)!
        let event = try JSONDecoder().decode(GEvent.self, from: raw)
        let cal = try XCTUnwrap(CalEvent(accountID: "me@x.com", calendarID: "me@x.com", event: event, raw: raw))
        var draft = EventDraft(editing: cal)
        XCTAssertEqual(draft.guests, "a@y.com, b@y.com")
        draft.guests = "a@y.com, c@z.com"
        let attendees = try XCTUnwrap(draft.apiObject(original: raw, includeRecurrence: false)["attendees"] as? [[String: Any]])
        let emails = attendees.compactMap { $0["email"] as? String }
        XCTAssertEqual(Set(emails), ["me@x.com", "a@y.com", "c@z.com"])
        XCTAssertEqual(attendees.first { $0["email"] as? String == "a@y.com" }?["responseStatus"] as? String, "accepted")
    }

    func testEventOccursOnEachDayItSpans() throws {
        var event = GEvent(id: "x", summary: "Trip")
        event.start = GEventDateTime(date: "2026-12-24")
        event.end = GEventDateTime(date: "2026-12-26")
        let e = try XCTUnwrap(CalEvent(accountID: "a", calendarID: "a", event: event, raw: Data()))
        let cal = Calendar.current
        XCTAssertTrue(e.isAllDay)
        XCTAssertTrue(e.occurs(on: cal.date(from: DateComponents(year: 2026, month: 12, day: 25))!))
        XCTAssertFalse(e.occurs(on: cal.date(from: DateComponents(year: 2026, month: 12, day: 26))!))
    }

    func testAccessProblemClassification() {
        let scope = APIError.http(403, #"{"error":{"status":"PERMISSION_DENIED","details":[{"reason":"ACCESS_TOKEN_SCOPE_INSUFFICIENT"}]}}"#)
        XCTAssertEqual(AccessProblem.from(scope, account: "a", service: "Google Calendar", apiID: "calendar-json.googleapis.com").kind, .needsPermission)
        let body = #"{"error":{"message":"Google Calendar API has not been used in project 9 before or it is disabled. Enable it by visiting https://console.developers.google.com/apis/api/calendar-json.googleapis.com/overview?project=9 then retry."}}"#
        let disabled = AccessProblem.from(APIError.http(403, body), account: "a", service: "Google Calendar", apiID: "calendar-json.googleapis.com")
        XCTAssertEqual(disabled.kind, .apiDisabled(enableURL: URL(string: "https://console.developers.google.com/apis/api/calendar-json.googleapis.com/overview?project=9")))
    }

    func testContactDraftRoundTrip() {
        var person = GPerson(resourceName: "people/c1", etag: "E")
        person.names = [GPersonName(displayName: "Ada Lovelace", givenName: "Ada", familyName: "Lovelace", middleName: "King")]
        person.emailAddresses = [GPersonEmail(value: "ada@x.com", type: "work")]
        person.birthdays = [GPersonBirthday(date: GPersonDate(year: nil, month: 12, day: 10))]
        var draft = ContactDraft(editing: ContactRef(accountID: "me", person: person))
        draft.phones.append(.init(label: "mobile", value: "555 0100"))
        draft.emails.append(.init(label: "home", value: "  "))
        let out = draft.person()
        XCTAssertEqual(out.resourceName, "people/c1")
        XCTAssertEqual(out.etag, "E")
        XCTAssertEqual(out.name?.givenName, "Ada")
        XCTAssertEqual(out.name?.middleName, "King")
        XCTAssertEqual(out.emailAddresses?.map(\.value), ["ada@x.com"])
        XCTAssertEqual(out.phoneNumbers?.first?.value, "555 0100")
        XCTAssertEqual(out.birthdays?.first?.date?.month, 12)
        XCTAssertNil(out.birthdays?.first?.date?.year)
    }
}

final class MessageInsightsTests: XCTestCase {
    func testFindsVerificationCodes() {
        XCTAssertEqual(VerificationCode.find(subject: "Your sign-in code", text: "Your verification code is 482 913. It expires in 10 minutes."), "482913")
        XCTAssertEqual(VerificationCode.find(subject: "", text: "G-731904 is your Google verification code."), "731904")
        XCTAssertEqual(VerificationCode.find(subject: "", text: "Use code: AB12CD to finish signing in."), "AB12CD")
        XCTAssertEqual(VerificationCode.find(subject: "Security alert", text: "Enter 5521 to confirm. Your one-time passcode expires soon."), "5521")
    }

    func testIgnoresNumbersThatAreNotCodes() {
        XCTAssertNil(VerificationCode.find(subject: "Order #48213 shipped", text: "Your order total was $129.99. Call 555-1234."))
        XCTAssertNil(VerificationCode.find(subject: "", text: "Ship to Austin TX, zip code 78701."))
        XCTAssertNil(VerificationCode.find(subject: "", text: "Use promo code SAVE2027 at checkout."))
        XCTAssertNil(VerificationCode.find(subject: "Your code", text: "Copyright 2026. All rights reserved."))
    }

    func testMakesTimedAndAllDayEvents() {
        let cal = Calendar.current
        let practice = EventSuggester.makeEvent(title: "first practice", date: "2027-01-08", startTime: "17:30", endTime: "19:00",
                                                endDate: "", location: "Lions Park")!
        XCTAssertEqual(practice.title, "First practice")
        XCTAssertFalse(practice.isAllDay)
        XCTAssertEqual(cal.dateComponents([.month, .day, .hour, .minute], from: practice.start), DateComponents(month: 1, day: 8, hour: 17, minute: 30))
        XCTAssertEqual(practice.end.timeIntervalSince(practice.start), 90 * 60)
        XCTAssertEqual(practice.location, "Lions Park")

        // A range squeezed into the date field still becomes a multi-day, all-day event.
        let trip = EventSuggester.makeEvent(title: "Tournament", date: "2027-02-12 to 2027-02-14", startTime: "", endTime: "", endDate: "", location: "")!
        XCTAssertTrue(trip.isAllDay)
        XCTAssertEqual(cal.component(.day, from: trip.start), 12)
        XCTAssertEqual(cal.component(.day, from: trip.end), 14)

        let late = EventSuggester.makeEvent(title: "Concert", date: "2027-03-01", startTime: "9:30 PM", endTime: "12:30 AM", endDate: "", location: "")!
        XCTAssertEqual(late.end.timeIntervalSince(late.start), 3 * 3600)
        XCTAssertNil(EventSuggester.makeEvent(title: "Nothing", date: "soon", startTime: "", endTime: "", endDate: "", location: ""))
    }

    func testDetectorFallbackFindsDates() {
        let sent = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 17))!
        let events = EventSuggester.tidy(EventSuggester.detectorEvents(
            subject: "Spring schedule", text: "First practice is January 8, 2027 at 5:30 PM. Picture day is January 16, 2027.", sent: sent))
        XCTAssertEqual(events.count, 2)
        XCTAssertFalse(events[0].isAllDay)
        XCTAssertTrue(events[1].isAllDay)
        XCTAssertEqual(events[0].title, "Spring schedule")
    }

    func testRefineFillsGapsAndAddsContext() {
        let cal = Calendar.current
        let sent = cal.date(from: DateComponents(year: 2026, month: 12, day: 18))!
        let text = "Hi all!Students will sing at the Winter concert on January 21st as well as the Spring show on March 4th-5th. "
            + "Required Dates for our Blue Group (1st period)January 12th - AFTER SCHOOL\n|\npractice in the gym.  3:30pm - 4:30pm"
        // The model found only the practice, in the wrong year, with an invented time.
        let practice = EventSuggester.makeEvent(title: "Practice", date: "2026-01-12", startTime: "08:00", endTime: "",
                                                endDate: "", location: "")!
        let events = EventSuggester.tidy(EventSuggester.refine([EventSuggester.inferYear(practice, sent: sent)],
                                                               subject: "Dates", text: text, sent: sent))
        XCTAssertEqual(events.map(\.title), ["Practice", "Winter concert", "Spring show"])
        XCTAssertTrue(events[0].isAllDay, "8:00 isn't in the email")
        XCTAssertEqual(cal.dateComponents([.year, .month, .day], from: events[0].start), DateComponents(year: 2027, month: 1, day: 12))
        XCTAssertTrue(events[0].context.hasPrefix("Required Dates for our Blue Group (1st period): January 12th"), events[0].context)
        XCTAssertEqual(cal.component(.day, from: events[2].end), 5)
        XCTAssertFalse(events.contains { cal.isDate($0.start, inSameDayAs: sent) }, "a bare time isn't a date")
    }

    func testMentionsTime() {
        let cal = Calendar.current
        let d = cal.date(from: DateComponents(year: 2027, month: 1, day: 8, hour: 17, minute: 30))!
        XCTAssertTrue(EventSuggester.mentionsTime(of: d, in: "practice 5:30pm - 7pm"))
        XCTAssertTrue(EventSuggester.mentionsTime(of: d, in: "starts at 17:30"))
        XCTAssertFalse(EventSuggester.mentionsTime(of: d, in: "during 8th period"))
    }

    func testDeadlineUsesTheWrittenDate() {
        let cal = Calendar.current
        let sent = cal.date(from: DateComponents(year: 2026, month: 12, day: 18))!
        let events = EventSuggester.refine([], subject: "Season", text: "Registration fees are due by January 4.", sent: sent)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(cal.dateComponents([.year, .month, .day], from: events[0].start), DateComponents(year: 2027, month: 1, day: 4))
        XCTAssertEqual(events[0].title, "Registration fees")
    }

    func testContactsDedupeKeepsNewestCopy() {
        let old = ContactRef(accountID: "a@x.com", person: GPerson(resourceName: "people/c1", etag: "old"))
        let other = ContactRef(accountID: "a@x.com", person: GPerson(resourceName: "people/c2", etag: "E"))
        let newer = ContactRef(accountID: "a@x.com", person: GPerson(resourceName: "people/c1", etag: "new"))
        let sameIDOtherAccount = ContactRef(accountID: "b@x.com", person: GPerson(resourceName: "people/c1", etag: "B"))
        let unique = ContactsModel.unique([old, other, old, newer, sameIDOtherAccount, other])
        XCTAssertEqual(unique.map(\.id), ["a@x.com|people/c1", "b@x.com|people/c1", "a@x.com|people/c2"])
        XCTAssertEqual(unique.first?.person.etag, "new")
    }
}
