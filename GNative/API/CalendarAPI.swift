import Foundation

// MARK: - Models

struct GReminder: Codable, Hashable, Sendable {
    var method: String
    var minutes: Int
}

struct GCalendarListEntry: Codable, Hashable, Sendable {
    var id: String
    var summary: String?
    var summaryOverride: String?
    var description: String?
    var backgroundColor: String?
    var foregroundColor: String?
    var accessRole: String?
    var primary: Bool?
    var selected: Bool?
    var hidden: Bool?
    var timeZone: String?
    var defaultReminders: [GReminder]?

    var name: String { summaryOverride ?? summary ?? id }
    var canEdit: Bool { accessRole == "owner" || accessRole == "writer" }
}

struct GCalendarList: Decodable {
    var items: [GCalendarListEntry]?
    var nextPageToken: String?
}

struct GEventDateTime: Codable, Hashable, Sendable {
    var date: String?
    var dateTime: String?
    var timeZone: String?
}

struct GAttendee: Codable, Hashable, Sendable {
    var email: String?
    var displayName: String?
    var responseStatus: String?
    var organizer: Bool?
    var isSelf: Bool?
    var optional: Bool?
    var resource: Bool?

    enum CodingKeys: String, CodingKey {
        case email, displayName, responseStatus, organizer, optional, resource
        case isSelf = "self"
    }

    var name: String { displayName.flatMap { $0.isEmpty ? nil : $0 } ?? email ?? "" }
}

struct GEventPerson: Codable, Hashable, Sendable {
    var email: String?
    var displayName: String?
    var isSelf: Bool?

    enum CodingKeys: String, CodingKey {
        case email, displayName
        case isSelf = "self"
    }
}

struct GConferenceData: Codable, Hashable, Sendable {
    struct EntryPoint: Codable, Hashable, Sendable {
        var entryPointType: String?
        var uri: String?
        var label: String?
    }
    struct Solution: Codable, Hashable, Sendable {
        var name: String?
    }
    var entryPoints: [EntryPoint]?
    var conferenceSolution: Solution?
}

struct GEventReminders: Codable, Hashable, Sendable {
    var useDefault: Bool?
    var overrides: [GReminder]?
}

struct GEvent: Codable, Hashable, Sendable {
    var id: String
    var status: String?
    var htmlLink: String?
    var summary: String?
    var description: String?
    var location: String?
    var colorId: String?
    var start: GEventDateTime?
    var end: GEventDateTime?
    var recurringEventId: String?
    var recurrence: [String]?
    var attendees: [GAttendee]?
    var organizer: GEventPerson?
    var hangoutLink: String?
    var conferenceData: GConferenceData?
    var reminders: GEventReminders?
    var eventType: String?
    var transparency: String?

    var videoURL: URL? {
        if let uri = conferenceData?.entryPoints?.first(where: { $0.entryPointType == "video" })?.uri { return URL(string: uri) }
        return hangoutLink.flatMap(URL.init(string:))
    }

    var selfAttendee: GAttendee? { attendees?.first { $0.isSelf == true } }
}

struct GEventList: Decodable {
    var items: [GEvent]?
    var nextPageToken: String?
}

/// Google Calendar's fixed event colors (colorId 1–11).
enum GoogleEventColors {
    static let background: [String: String] = [
        "1": "#7986cb", "2": "#33b679", "3": "#8e24aa", "4": "#e67c73", "5": "#f6bf26", "6": "#f4511e",
        "7": "#039be5", "8": "#616161", "9": "#3f51b5", "10": "#0b8043", "11": "#d50000",
    ]
}

// MARK: - Date handling

enum CalendarDates {
    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    nonisolated(unsafe) private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()

    static func parse(_ value: GEventDateTime?) -> (date: Date, allDay: Bool)? {
        guard let value else { return nil }
        if let dt = value.dateTime {
            guard let d = iso.date(from: dt) ?? isoFractional.date(from: dt) else { return nil }
            return (d, false)
        }
        if let day = value.date, let d = dayDate(day) { return (d, true) }
        return nil
    }

    /// "2026-12-18" → local midnight.
    static func dayDate(_ string: String) -> Date? {
        let parts = string.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    static func dayString(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func rfc3339(_ date: Date) -> String { iso.string(from: date) }
}

// MARK: - API

/// Typed wrapper over the Google Calendar API v3.
final class CalendarAPI: @unchecked Sendable {
    let client: GoogleClient
    private let base = "https://www.googleapis.com/calendar/v3/"

    init(client: GoogleClient) { self.client = client }

    private func url(_ path: String, _ query: [URLQueryItem] = []) -> URL {
        var comps = URLComponents(string: base + path)!
        if !query.isEmpty { comps.queryItems = query }
        return comps.url!
    }

    private static func escape(_ id: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/#?@")
        return id.addingPercentEncoding(withAllowedCharacters: allowed) ?? id
    }

    func calendarList() async throws -> [GCalendarListEntry] {
        var out: [GCalendarListEntry] = []
        var page: String?
        repeat {
            var q = [URLQueryItem(name: "maxResults", value: "250")]
            if let page { q.append(URLQueryItem(name: "pageToken", value: page)) }
            let list: GCalendarList = try await client.json("GET", url("users/me/calendarList", q))
            out += list.items ?? []
            page = list.nextPageToken
        } while page != nil
        return out
    }

    /// Events overlapping [from, to), recurring events expanded into instances.
    /// Returns each event with its raw JSON so edits can keep fields GNative doesn't model.
    func events(calendarID: String, from: Date, to: Date, query: String? = nil) async throws -> [(GEvent, Data)] {
        var out: [(GEvent, Data)] = []
        var page: String?
        repeat {
            var q = [
                URLQueryItem(name: "timeMin", value: CalendarDates.rfc3339(from)),
                URLQueryItem(name: "timeMax", value: CalendarDates.rfc3339(to)),
                URLQueryItem(name: "singleEvents", value: "true"),
                URLQueryItem(name: "orderBy", value: "startTime"),
                URLQueryItem(name: "maxResults", value: "2500"),
            ]
            if let query { q.append(URLQueryItem(name: "q", value: query)) }
            if let page { q.append(URLQueryItem(name: "pageToken", value: page)) }
            var req = URLRequest(url: url("calendars/\(Self.escape(calendarID))/events", q))
            req.httpMethod = "GET"
            let (data, _) = try await client.data(req)
            let list = try JSONDecoder().decode(GEventList.self, from: data)
            let raws = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["items"] as? [[String: Any]] ?? []
            for (index, event) in (list.items ?? []).enumerated() {
                let raw = index < raws.count ? (try? JSONSerialization.data(withJSONObject: raws[index])) ?? Data() : Data()
                out.append((event, raw))
            }
            page = list.nextPageToken
        } while page != nil
        return out
    }

    /// Sends a JSON object (built with JSONSerialization, so explicit nulls clear fields).
    private func send(_ method: String, _ url: URL, object: [String: Any]?) async throws -> (GEvent, Data) {
        var req = URLRequest(url: url)
        req.httpMethod = method
        if let object {
            req.httpBody = try JSONSerialization.data(withJSONObject: object)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, _) = try await client.data(req, retries: 2)
        return (try JSONDecoder().decode(GEvent.self, from: data), data)
    }

    func insert(calendarID: String, object: [String: Any], notify: Bool) async throws -> (GEvent, Data) {
        try await send("POST", url("calendars/\(Self.escape(calendarID))/events", [
            URLQueryItem(name: "conferenceDataVersion", value: "1"),
            URLQueryItem(name: "sendUpdates", value: notify ? "all" : "none"),
        ]), object: object)
    }

    func patch(calendarID: String, eventID: String, object: [String: Any], notify: Bool) async throws -> (GEvent, Data) {
        try await send("PATCH", url("calendars/\(Self.escape(calendarID))/events/\(Self.escape(eventID))", [
            URLQueryItem(name: "conferenceDataVersion", value: "1"),
            URLQueryItem(name: "sendUpdates", value: notify ? "all" : "none"),
        ]), object: object)
    }

    func move(calendarID: String, eventID: String, to destination: String) async throws -> (GEvent, Data) {
        try await send("POST", url("calendars/\(Self.escape(calendarID))/events/\(Self.escape(eventID))/move", [
            URLQueryItem(name: "destination", value: destination),
        ]), object: nil)
    }

    func delete(calendarID: String, eventID: String, notify: Bool) async throws {
        var req = URLRequest(url: url("calendars/\(Self.escape(calendarID))/events/\(Self.escape(eventID))", [
            URLQueryItem(name: "sendUpdates", value: notify ? "all" : "none"),
        ]))
        req.httpMethod = "DELETE"
        do {
            _ = try await client.data(req, retries: 2)
        } catch APIError.http(let code, _, _) where code == 410 || code == 404 {
            // Already gone.
        }
    }
}
