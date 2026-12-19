import AppKit
import Foundation
import Observation
import SwiftUI

/// One calendar from one account's calendar list.
struct CalendarRef: Identifiable, Hashable {
    let accountID: String
    var entry: GCalendarListEntry

    var id: String { "\(accountID)|\(entry.id)" }
    var name: String { entry.name }
    var colorHex: String { entry.backgroundColor ?? "#4285f4" }
    var canEdit: Bool { entry.canEdit }
}

/// One event (or one occurrence of a repeating event) on a calendar.
struct CalEvent: Identifiable, Hashable {
    let accountID: String
    let calendarID: String
    var event: GEvent
    /// The event as Google returned it, so edits keep fields GNative doesn't model.
    var raw: Data
    var start: Date
    var end: Date
    var isAllDay: Bool

    var id: String { "\(accountID)|\(calendarID)|\(event.id)" }
    var calendarKey: String { "\(accountID)|\(calendarID)" }
    var title: String { (event.summary?.isEmpty == false ? event.summary : nil) ?? "(No title)" }
    var isRecurring: Bool { event.recurringEventId != nil || event.recurrence != nil }

    init?(accountID: String, calendarID: String, event: GEvent, raw: Data) {
        guard event.status != "cancelled",
              let s = CalendarDates.parse(event.start), let e = CalendarDates.parse(event.end) else { return nil }
        self.accountID = accountID
        self.calendarID = calendarID
        self.event = event
        self.raw = raw
        start = s.date
        end = max(e.date, s.date)
        isAllDay = s.allDay
    }

    /// Whether the event shows on the given local day.
    func occurs(on day: Date, calendar: Calendar = .current) -> Bool {
        let dayStart = calendar.startOfDay(for: day)
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return false }
        if start == end { return start >= dayStart && start < dayEnd }
        return start < dayEnd && end > dayStart
    }

    /// True when the signed-in person is a guest who can answer the invitation.
    var canRespond: Bool {
        guard let me = event.selfAttendee else { return false }
        return me.organizer != true
    }
}

/// What the event editor edits; turned into a Calendar API object on save.
struct EventDraft: Identifiable {
    enum Repeat: String, CaseIterable, Identifiable {
        case none, daily, weekdays, weekly, monthly, yearly
        var id: String { rawValue }
        var title: String {
            switch self {
            case .none: "Never"
            case .daily: "Every Day"
            case .weekdays: "Every Weekday"
            case .weekly: "Every Week"
            case .monthly: "Every Month"
            case .yearly: "Every Year"
            }
        }
        var rule: String? {
            switch self {
            case .none: nil
            case .daily: "RRULE:FREQ=DAILY"
            case .weekdays: "RRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR"
            case .weekly: "RRULE:FREQ=WEEKLY"
            case .monthly: "RRULE:FREQ=MONTHLY"
            case .yearly: "RRULE:FREQ=YEARLY"
            }
        }
    }

    /// Alert choices; `nil` minutes means the calendar's default alerts.
    static let alertChoices: [(title: String, minutes: Int?)] = [
        ("Calendar default", nil), ("None", -1), ("At time of event", 0), ("5 minutes before", 5),
        ("10 minutes before", 10), ("15 minutes before", 15), ("30 minutes before", 30),
        ("1 hour before", 60), ("2 hours before", 120), ("1 day before", 1440), ("2 days before", 2880),
    ]

    let id = UUID()
    var existing: CalEvent?
    var calendarKey: String
    var title = ""
    var location = ""
    var notes = ""
    var isAllDay = false
    var start: Date
    var end: Date
    var guests = ""
    var alertMinutes: Int?
    var repeatRule: Repeat = .none
    var addVideoCall = false

    init(calendarKey: String, start: Date, end: Date, isAllDay: Bool = false) {
        self.calendarKey = calendarKey
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
    }

    init(editing event: CalEvent) {
        existing = event
        calendarKey = event.calendarKey
        title = event.event.summary ?? ""
        location = event.event.location ?? ""
        notes = HTMLEntities.plainText(fromHTML: event.event.description ?? "")
        isAllDay = event.isAllDay
        start = event.start
        // All-day ends are exclusive in the API; the editor shows the last day.
        end = event.isAllDay ? (Calendar.current.date(byAdding: .day, value: -1, to: event.end) ?? event.start) : event.end
        guests = (event.event.attendees ?? []).filter { $0.isSelf != true && $0.resource != true }.compactMap(\.email).joined(separator: ", ")
        if let reminders = event.event.reminders, reminders.useDefault == false {
            alertMinutes = reminders.overrides?.first?.minutes ?? -1
        }
        if let rule = event.event.recurrence?.first {
            repeatRule = Repeat.allCases.first { $0.rule == rule } ?? .none
        }
    }

    var guestEmails: [String] {
        guests.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " || $0 == "\n" })
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "<>")) }
            .filter { $0.contains("@") }
    }

    /// The JSON object for insert or patch. `original` is the event's raw JSON, so existing
    /// guests keep their response status. Explicit nulls clear the other kind of start/end.
    func apiObject(original: Data?, includeTimes: Bool = true, includeRecurrence: Bool) -> [String: Any] {
        var object: [String: Any] = [
            "summary": title,
            "location": location,
            "description": notes,
        ]
        if includeTimes {
            if isAllDay {
                let lastDay = max(Calendar.current.startOfDay(for: end), Calendar.current.startOfDay(for: start))
                let endExclusive = Calendar.current.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay
                object["start"] = ["date": CalendarDates.dayString(start), "dateTime": NSNull(), "timeZone": NSNull()]
                object["end"] = ["date": CalendarDates.dayString(endExclusive), "dateTime": NSNull(), "timeZone": NSNull()]
            } else {
                let tz = TimeZone.current.identifier
                object["start"] = ["dateTime": CalendarDates.rfc3339(start), "timeZone": tz, "date": NSNull()]
                object["end"] = ["dateTime": CalendarDates.rfc3339(max(end, start)), "timeZone": tz, "date": NSNull()]
            }
        }

        let originalObject = original.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let originalAttendees = originalObject?["attendees"] as? [[String: Any]] ?? []
        let wanted = guestEmails.map { $0.lowercased() }
        var attendees: [[String: Any]] = originalAttendees.filter {
            // Keep yourself and rooms; keep guests still in the list.
            ($0["self"] as? Bool) == true || ($0["resource"] as? Bool) == true
                || wanted.contains(($0["email"] as? String ?? "").lowercased())
        }
        let have = Set(attendees.compactMap { ($0["email"] as? String)?.lowercased() })
        for email in guestEmails where !have.contains(email.lowercased()) {
            attendees.append(["email": email])
        }
        if !attendees.isEmpty || !originalAttendees.isEmpty { object["attendees"] = attendees }

        if let minutes = alertMinutes {
            object["reminders"] = minutes < 0
                ? ["useDefault": false, "overrides": [] as [Any]]
                : ["useDefault": false, "overrides": [["method": "popup", "minutes": minutes]]]
        } else {
            object["reminders"] = ["useDefault": true]
        }

        if includeRecurrence {
            object["recurrence"] = repeatRule.rule.map { [$0] } ?? [] as [String]
        }

        if addVideoCall, existing?.event.videoURL == nil {
            object["conferenceData"] = ["createRequest": [
                "requestId": UUID().uuidString,
                "conferenceSolutionKey": ["type": "hangoutsMeet"],
            ]]
        }
        return object
    }
}

/// Google Calendar for every signed-in account: calendars, the events around the date being
/// viewed, and edits. Calendar has no push for desktop apps, so it refreshes on a timer, when
/// the app becomes active, and after each change.
@MainActor @Observable
final class CalendarModel {
    enum Mode: String, CaseIterable, Identifiable {
        case day, week, month
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    enum ApplyTo { case thisEvent, allEvents }

    var calendars: [CalendarRef] = []
    var events: [CalEvent] = []
    var problems: [String: AccessProblem] = [:]
    var isLoading = false
    var errorMessage: String?

    var mode: Mode = Mode(rawValue: UserDefaults.standard.string(forKey: "calendar.mode") ?? "") ?? .week {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "calendar.mode"); ensureLoaded() }
    }
    var focusDate = Date() {
        didSet { ensureLoaded() }
    }
    var hiddenCalendars: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "calendar.hidden") ?? []) {
        didSet { UserDefaults.standard.set(Array(hiddenCalendars), forKey: "calendar.hidden"); ensureLoaded(force: true) }
    }
    var selectedEventID: String?
    /// Which occurrence on screen shows the details popover (an event can span several days).
    var selectedAnchor: String?
    var editing: EventDraft?

    var searchText = ""
    var searchResults: [CalEvent] = []
    var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespaces).isEmpty }

    private weak var mail: MailModel?
    private var loadedRange: DateInterval?
    private var loadTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var refreshTimer: Task<Void, Never>?
    private var started = false
    private var demoEvents: [CalEvent] = []

    var cal: Calendar { .current }

    var isDemo: Bool { mail?.isDemo ?? false }

    func attach(_ mail: MailModel) {
        self.mail = mail
    }

    /// Loads calendars and events the first time Calendar is shown, then keeps them fresh.
    func startIfNeeded() {
        guard !started, let mail else { return }
        started = true
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refreshTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 300 * 1_000_000_000)
                await self?.refreshNow()
            }
        }
        if mail.isDemo {
            loadDemo()
            return
        }
        Task { await reloadCalendars() }
    }

    func refresh() {
        guard started else { return }
        Task { await refreshNow() }
    }

    private func refreshNow() async {
        guard !isDemo else { return }
        await reloadCalendars()
    }

    // MARK: Ranges

    var visibleRange: DateInterval {
        switch mode {
        case .day:
            let start = cal.startOfDay(for: focusDate)
            return DateInterval(start: start, end: cal.date(byAdding: .day, value: 1, to: start)!)
        case .week:
            let start = startOfWeek(focusDate)
            return DateInterval(start: start, end: cal.date(byAdding: .day, value: 7, to: start)!)
        case .month:
            let start = monthGridStart(focusDate)
            return DateInterval(start: start, end: cal.date(byAdding: .day, value: 42, to: start)!)
        }
    }

    func startOfWeek(_ date: Date) -> Date {
        cal.dateInterval(of: .weekOfYear, for: date)?.start ?? cal.startOfDay(for: date)
    }

    func monthGridStart(_ date: Date) -> Date {
        let first = cal.dateInterval(of: .month, for: date)?.start ?? date
        return startOfWeek(first)
    }

    /// Fetches a margin around what's on screen so moving a little doesn't wait on the network.
    private var fetchRange: DateInterval {
        let month = cal.dateInterval(of: .month, for: focusDate) ?? visibleRange
        let start = min(visibleRange.start, monthGridStart(cal.date(byAdding: .month, value: -1, to: month.start)!))
        let end = max(visibleRange.end, cal.date(byAdding: .day, value: 42, to: monthGridStart(cal.date(byAdding: .month, value: 1, to: month.start)!))!)
        return DateInterval(start: start, end: end)
    }

    private func ensureLoaded(force: Bool = false) {
        guard started, !isDemo else { return }
        if !force, let loaded = loadedRange, loaded.start <= visibleRange.start, loaded.end >= visibleRange.end { return }
        Task { await reloadEvents() }
    }

    // MARK: Navigation

    func goToday() { focusDate = Date() }

    func step(_ direction: Int) {
        let unit: Calendar.Component = mode == .day ? .day : (mode == .week ? .weekOfYear : .month)
        focusDate = cal.date(byAdding: unit, value: direction, to: focusDate) ?? focusDate
    }

    var title: String {
        let f = DateFormatter()
        switch mode {
        case .day:
            f.setLocalizedDateFormatFromTemplate("EEEEMMMMdyyyy")
            return f.string(from: focusDate)
        case .week, .month:
            f.setLocalizedDateFormatFromTemplate("MMMMyyyy")
            return f.string(from: mode == .week ? startOfWeek(focusDate) : focusDate)
        }
    }

    // MARK: Lookups

    var visibleCalendars: [CalendarRef] { calendars.filter { !hiddenCalendars.contains($0.id) } }

    func calendar(_ key: String) -> CalendarRef? { calendars.first { $0.id == key } }

    func colorHex(for event: CalEvent) -> String {
        if let id = event.event.colorId, let hex = GoogleEventColors.background[id] { return hex }
        return calendar(event.calendarKey)?.colorHex ?? "#4285f4"
    }

    func events(on day: Date) -> [CalEvent] {
        shownEvents.filter { $0.occurs(on: day) }.sorted {
            if $0.isAllDay != $1.isAllDay { return $0.isAllDay }
            return $0.start < $1.start
        }
    }

    var shownEvents: [CalEvent] {
        let visible = Set(visibleCalendars.map(\.id))
        return events.filter { visible.contains($0.calendarKey) }
    }

    var selectedEvent: CalEvent? {
        guard let id = selectedEventID else { return nil }
        return events.first { $0.id == id } ?? searchResults.first { $0.id == id }
    }

    /// Calendars new events can go in, primary calendars first.
    var writableCalendars: [CalendarRef] {
        calendars.filter(\.canEdit).sorted { ($0.entry.primary == true ? 0 : 1, $0.accountID) < ($1.entry.primary == true ? 0 : 1, $1.accountID) }
    }

    var defaultCalendarKey: String? {
        let last = UserDefaults.standard.string(forKey: "calendar.lastUsed")
        if let last, writableCalendars.contains(where: { $0.id == last }) { return last }
        return writableCalendars.first?.id
    }

    // MARK: Selection

    func select(_ event: CalEvent, on day: Date) {
        selectedEventID = event.id
        selectedAnchor = "\(event.id)@\(CalendarDates.dayString(day))"
    }

    func popoverBinding(for event: CalEvent, on day: Date, enabled: Bool = true) -> Binding<Bool> {
        let anchor = "\(event.id)@\(CalendarDates.dayString(day))"
        return Binding(
            get: { [weak self] in enabled && self?.selectedAnchor == anchor && self?.selectedEventID == event.id },
            set: { [weak self] shown in
                if !shown, self?.selectedAnchor == anchor { self?.selectedAnchor = nil }
            }
        )
    }

    // MARK: Loading

    func reloadCalendars() async {
        guard let mail, !isDemo else { return }
        var all: [CalendarRef] = []
        await withTaskGroup(of: (String, Result<[GCalendarListEntry], Error>).self) { group in
            for account in mail.accounts where !account.needsReauth {
                let api = account.calendarAPI
                let id = account.id
                group.addTask {
                    // Kept as separate statements: the one-line `return (id, .success(try await …))`
                    // never resumed the group in optimized (Release) builds.
                    let result: Result<[GCalendarListEntry], Error>
                    do {
                        result = .success(try await api.calendarList())
                    } catch {
                        result = .failure(error)
                    }
                    return (id, result)
                }
            }
            for await (accountID, result) in group {
                switch result {
                case .success(let entries):
                    problems[accountID] = nil
                    all += entries.filter { $0.hidden != true }.map { CalendarRef(accountID: accountID, entry: $0) }
                case .failure(let error):
                    if error.isCancellation { continue }
                    problems[accountID] = AccessProblem.from(error, account: accountID, service: "Google Calendar", apiID: "calendar-json.googleapis.com")
                    all += calendars.filter { $0.accountID == accountID }
                }
            }
        }
        let order = mail.accounts.map(\.id)
        calendars = all.sorted {
            let a = order.firstIndex(of: $0.accountID) ?? 0, b = order.firstIndex(of: $1.accountID) ?? 0
            if a != b { return a < b }
            if ($0.entry.primary == true) != ($1.entry.primary == true) { return $0.entry.primary == true }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        await reloadEvents()
    }

    func reloadEvents() async {
        guard let mail, !isDemo else { return }
        loadTask?.cancel()
        let range = fetchRange
        let targets = visibleCalendars
        let accounts = Dictionary(uniqueKeysWithValues: mail.accounts.map { ($0.id, $0.calendarAPI) })
        let task = Task { [weak self] in
            guard let self else { return }
            self.isLoading = true
            defer { self.isLoading = false }
            var fetched: [CalEvent] = []
            var failed: Set<String> = []
            await withTaskGroup(of: (String, [CalEvent]?).self) { group in
                for ref in targets {
                    guard let api = accounts[ref.accountID] else { continue }
                    group.addTask {
                        do {
                            let items = try await api.events(calendarID: ref.entry.id, from: range.start, to: range.end)
                            return (ref.id, items.compactMap { CalEvent(accountID: ref.accountID, calendarID: ref.entry.id, event: $0.0, raw: $0.1) })
                        } catch {
                            return (ref.id, nil)
                        }
                    }
                }
                for await (key, items) in group {
                    if let items { fetched += items } else { failed.insert(key) }
                }
            }
            guard !Task.isCancelled else { return }
            // Keep what we had for calendars that failed this time.
            let kept = self.events.filter { failed.contains($0.calendarKey) }
            self.events = Self.dedupe(fetched + kept)
            self.loadedRange = range
        }
        loadTask = task
        await task.value
    }

    /// The same event can appear on several of your calendars (e.g. a shared one); show it once
    /// per calendar, but drop exact duplicates of an id within one calendar.
    private static func dedupe(_ events: [CalEvent]) -> [CalEvent] {
        var seen = Set<String>()
        return events.filter { seen.insert($0.id).inserted }
    }

    // MARK: Search

    func searchChanged() {
        searchTask?.cancel()
        let text = searchText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { searchResults = []; return }
        if isDemo {
            searchResults = shownEvents.filter { $0.title.localizedCaseInsensitiveContains(text) || ($0.event.location ?? "").localizedCaseInsensitiveContains(text) }
            return
        }
        guard let mail else { return }
        let targets = visibleCalendars
        let apis = Dictionary(uniqueKeysWithValues: mail.accounts.map { ($0.id, $0.calendarAPI) })
        let from = cal.date(byAdding: .year, value: -2, to: Date())!
        let to = cal.date(byAdding: .year, value: 2, to: Date())!
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            var found: [CalEvent] = []
            await withTaskGroup(of: [CalEvent].self) { group in
                for ref in targets {
                    guard let api = apis[ref.accountID] else { continue }
                    group.addTask {
                        let items = (try? await api.events(calendarID: ref.entry.id, from: from, to: to, query: text)) ?? []
                        return items.compactMap { CalEvent(accountID: ref.accountID, calendarID: ref.entry.id, event: $0.0, raw: $0.1) }
                    }
                }
                for await items in group { found += items }
            }
            guard !Task.isCancelled else { return }
            self?.searchResults = Self.dedupe(found).sorted { $0.start < $1.start }
        }
    }

    // MARK: Editing

    func newEvent(at start: Date? = nil, allDay: Bool = false) {
        guard let key = defaultCalendarKey else {
            errorMessage = "There's no calendar you can add events to."
            return
        }
        let begin: Date
        if let start {
            begin = start
        } else {
            // Next half hour on the day being viewed.
            let now = Date()
            let base = cal.isDate(focusDate, inSameDayAs: now) ? now : cal.date(bySettingHour: 9, minute: 0, second: 0, of: focusDate)!
            let minute = cal.component(.minute, from: base)
            begin = cal.date(byAdding: .minute, value: minute < 30 ? 30 - minute : 60 - minute, to: base)!.addingTimeInterval(-Double(cal.component(.second, from: base)))
        }
        let end = allDay ? begin : begin.addingTimeInterval(3600)
        editing = EventDraft(calendarKey: key, start: allDay ? cal.startOfDay(for: begin) : begin, end: end, isAllDay: allDay)
    }

    /// Adds events found in a message to one calendar. Returns how many were added; stops at the
    /// first failure (its error is in `errorMessage`).
    func add(_ suggestions: [SuggestedEvent], to calendarKey: String, notes: String) async -> Int {
        var added = 0
        for s in suggestions {
            var draft = EventDraft(calendarKey: calendarKey, start: s.start, end: s.end, isAllDay: s.isAllDay)
            draft.title = s.title
            draft.location = s.location
            draft.notes = s.context.isEmpty ? notes : "\(s.context)\n\n\(notes)"
            guard await save(draft) else { break }
            added += 1
        }
        selectedEventID = nil
        return added
    }

    /// Whether a loaded event already has this title on this day.
    func hasEvent(titled title: String, on date: Date) -> Bool {
        events.contains { cal.isDate($0.start, inSameDayAs: date) && $0.title.caseInsensitiveCompare(title) == .orderedSame }
    }

    /// Shows a day in Calendar.
    func show(_ date: Date) {
        focusDate = date
        UserDefaults.standard.set(AppSection.calendar.rawValue, forKey: AppSection.storageKey)
    }

    func edit(_ event: CalEvent) {
        editing = EventDraft(editing: event)
    }

    /// Saves the editor's draft. For a repeating event, `applyTo` says whether changes go to
    /// this occurrence or the whole series (times only change for this occurrence).
    func save(_ draft: EventDraft, applyTo: ApplyTo = .thisEvent) async -> Bool {
        guard let target = calendar(draft.calendarKey) else { return false }
        UserDefaults.standard.set(draft.calendarKey, forKey: "calendar.lastUsed")
        if isDemo { return saveDemo(draft, target: target) }
        guard let api = mail?.account(target.accountID)?.calendarAPI else { return false }
        let notify = !draft.guestEmails.isEmpty
        do {
            if let existing = draft.existing {
                guard let source = mail?.account(existing.accountID)?.calendarAPI else { return false }
                let series = applyTo == .allEvents ? existing.event.recurringEventId : nil
                let eventID = series ?? existing.event.id
                let object = draft.apiObject(original: existing.raw, includeTimes: series == nil,
                                             includeRecurrence: existing.event.recurringEventId == nil)
                var (updated, raw) = try await source.patch(calendarID: existing.calendarID, eventID: eventID, object: object, notify: notify)
                if existing.calendarKey != draft.calendarKey, existing.accountID == target.accountID {
                    (updated, raw) = try await source.move(calendarID: existing.calendarID, eventID: eventID, to: target.entry.id)
                }
                if series == nil, let event = CalEvent(accountID: target.accountID, calendarID: target.entry.id, event: updated, raw: raw) {
                    events.removeAll { $0.id == existing.id }
                    events.append(event)
                }
            } else {
                let object = draft.apiObject(original: nil, includeRecurrence: true)
                let (created, raw) = try await api.insert(calendarID: target.entry.id, object: object, notify: notify)
                if let event = CalEvent(accountID: target.accountID, calendarID: target.entry.id, event: created, raw: raw) {
                    events.append(event)
                    selectedEventID = event.id
                }
            }
            Task { await reloadEvents() }
            return true
        } catch {
            errorMessage = "Couldn’t save the event: \(error.localizedDescription)"
            return false
        }
    }

    func delete(_ event: CalEvent, applyTo: ApplyTo = .thisEvent) async {
        let series = applyTo == .allEvents ? event.event.recurringEventId : nil
        let notify = (event.event.attendees ?? []).contains { $0.isSelf != true }
        events.removeAll { series != nil ? $0.event.recurringEventId == series : $0.id == event.id }
        if selectedEventID == event.id { selectedEventID = nil }
        if isDemo { return }
        guard let api = mail?.account(event.accountID)?.calendarAPI else { return }
        do {
            try await api.delete(calendarID: event.calendarID, eventID: series ?? event.event.id, notify: notify)
        } catch {
            errorMessage = "Couldn’t delete the event: \(error.localizedDescription)"
        }
        Task { await reloadEvents() }
    }

    /// Accepts, declines or tentatively accepts an invitation ("accepted", "declined", "tentative").
    func respond(_ event: CalEvent, status: String) async {
        guard var object = try? JSONSerialization.jsonObject(with: event.raw) as? [String: Any],
              var attendees = object["attendees"] as? [[String: Any]],
              let index = attendees.firstIndex(where: { ($0["self"] as? Bool) == true }) else { return }
        attendees[index]["responseStatus"] = status
        object = ["attendees": attendees]
        if let i = events.firstIndex(where: { $0.id == event.id }),
           let a = events[i].event.attendees?.firstIndex(where: { $0.isSelf == true }) {
            events[i].event.attendees?[a].responseStatus = status
        }
        if isDemo { return }
        guard let api = mail?.account(event.accountID)?.calendarAPI else { return }
        do {
            let (updated, raw) = try await api.patch(calendarID: event.calendarID, eventID: event.event.id, object: object, notify: true)
            if let i = events.firstIndex(where: { $0.id == event.id }),
               let refreshed = CalEvent(accountID: event.accountID, calendarID: event.calendarID, event: updated, raw: raw) {
                events[i] = refreshed
            }
        } catch {
            errorMessage = "Couldn’t send your response: \(error.localizedDescription)"
        }
    }

    /// Moves a timed event to a new start, keeping its length (drag in Day and Week views).
    func move(_ event: CalEvent, toStart newStart: Date) async {
        guard newStart != event.start else { return }
        let length = event.end.timeIntervalSince(event.start)
        let newEnd = newStart.addingTimeInterval(length)
        guard let i = events.firstIndex(where: { $0.id == event.id }) else { return }
        let before = events[i]
        events[i].start = newStart
        events[i].end = newEnd
        if isDemo { return }
        guard let api = mail?.account(event.accountID)?.calendarAPI else { return }
        let tz = event.event.start?.timeZone ?? TimeZone.current.identifier
        let object: [String: Any] = [
            "start": ["dateTime": CalendarDates.rfc3339(newStart), "timeZone": tz],
            "end": ["dateTime": CalendarDates.rfc3339(newEnd), "timeZone": event.event.end?.timeZone ?? tz],
        ]
        let notify = (event.event.attendees ?? []).contains { $0.isSelf != true }
        do {
            let (updated, raw) = try await api.patch(calendarID: event.calendarID, eventID: event.event.id, object: object, notify: notify)
            if let j = events.firstIndex(where: { $0.id == event.id }),
               let refreshed = CalEvent(accountID: event.accountID, calendarID: event.calendarID, event: updated, raw: raw) {
                events[j] = refreshed
            }
        } catch {
            if let j = events.firstIndex(where: { $0.id == event.id }) { events[j] = before }
            errorMessage = "Couldn’t move the event: \(error.localizedDescription)"
        }
    }

    // MARK: Demo

    private func loadDemo() {
        guard let mail else { return }
        let palette = ["#4285f4", "#33b679", "#e67c73", "#8e24aa", "#f4511e"]
        var refs: [CalendarRef] = []
        for (i, account) in mail.accounts.enumerated() {
            let names = i == 0 ? ["Personal", "Family", "Holidays"] : ["Work", "Team"]
            for (j, name) in names.enumerated() {
                refs.append(CalendarRef(accountID: account.id, entry: GCalendarListEntry(
                    id: j == 0 ? account.id : "\(name.lowercased())@demo", summary: j == 0 ? account.id : name,
                    backgroundColor: palette[(i * 3 + j) % palette.count], accessRole: name == "Holidays" ? "reader" : "owner",
                    primary: j == 0)))
            }
        }
        calendars = refs
        let titles = ["Team standup", "Lunch with Alex", "Dentist", "Design review", "Gym", "1:1 with Priya",
                      "Dinner with Mom", "Kids’ recital", "Planning", "Coffee with Sam", "Flight to Denver", "Yoga"]
        let start = cal.date(byAdding: .day, value: -21, to: cal.startOfDay(for: Date()))!
        var made: [CalEvent] = []
        for d in 0..<56 {
            let day = cal.date(byAdding: .day, value: d, to: start)!
            let weekday = cal.component(.weekday, from: day)
            let count = (weekday == 1 || weekday == 7) ? 1 : 2 + d % 2
            for k in 0..<count {
                let hour = [9, 12, 15, 17][(d + k) % 4]
                let begin = cal.date(bySettingHour: hour, minute: (k % 2) * 30, second: 0, of: day)!
                let ref = refs[(d + k) % refs.count]
                let title = titles[(d * 3 + k) % titles.count]
                var event = GEvent(id: "demo\(d)_\(k)", status: "confirmed", summary: title)
                event.location = k == 1 ? "Conference Room B" : nil
                event.description = "A sample event to preview GNative’s calendar."
                event.start = GEventDateTime(dateTime: CalendarDates.rfc3339(begin))
                event.end = GEventDateTime(dateTime: CalendarDates.rfc3339(begin.addingTimeInterval(Double([30, 60, 90][k % 3]) * 60)))
                if title.contains("1:1") || title.contains("review") {
                    event.attendees = [GAttendee(email: ref.accountID, responseStatus: "needsAction", isSelf: true),
                                       GAttendee(email: "priya@example.com", displayName: "Priya Patel", responseStatus: "accepted", organizer: true)]
                    event.hangoutLink = "https://meet.google.com/abc-defg-hij"
                }
                if let e = CalEvent(accountID: ref.accountID, calendarID: ref.entry.id, event: event, raw: (try? JSONEncoder().encode(event)) ?? Data()) {
                    made.append(e)
                }
            }
            if d % 9 == 4 {
                var event = GEvent(id: "demoAll\(d)", status: "confirmed", summary: d % 2 == 0 ? "Vacation" : "Conference")
                event.start = GEventDateTime(date: CalendarDates.dayString(day))
                event.end = GEventDateTime(date: CalendarDates.dayString(cal.date(byAdding: .day, value: 2, to: day)!))
                if let e = CalEvent(accountID: refs[1].accountID, calendarID: refs[1].entry.id, event: event, raw: (try? JSONEncoder().encode(event)) ?? Data()) {
                    made.append(e)
                }
            }
        }
        events = made
        loadedRange = DateInterval(start: start, end: cal.date(byAdding: .day, value: 56, to: start)!)
    }

    private func saveDemo(_ draft: EventDraft, target: CalendarRef) -> Bool {
        var event = draft.existing?.event ?? GEvent(id: "demo-\(UUID().uuidString.prefix(8))", status: "confirmed")
        event.summary = draft.title
        event.location = draft.location
        event.description = draft.notes
        if draft.isAllDay {
            let endExclusive = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: max(draft.end, draft.start)))!
            event.start = GEventDateTime(date: CalendarDates.dayString(draft.start))
            event.end = GEventDateTime(date: CalendarDates.dayString(endExclusive))
        } else {
            event.start = GEventDateTime(dateTime: CalendarDates.rfc3339(draft.start))
            event.end = GEventDateTime(dateTime: CalendarDates.rfc3339(max(draft.end, draft.start)))
        }
        guard let made = CalEvent(accountID: target.accountID, calendarID: target.entry.id, event: event, raw: (try? JSONEncoder().encode(event)) ?? Data()) else { return false }
        if let existing = draft.existing { events.removeAll { $0.id == existing.id } }
        events.append(made)
        selectedEventID = made.id
        return true
    }
}
