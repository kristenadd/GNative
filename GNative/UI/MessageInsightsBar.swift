import AppKit
import SwiftUI

/// Banners under a message's header: a verification code to copy, and events to add to Calendar.
struct MessageInsightsBar: View {
    @Environment(CalendarModel.self) private var calendar
    let messageKey: String
    let summary: MessageSummary
    let messageBody: MessageBody

    @State private var code: String?
    @State private var copied = false
    @State private var events: [SuggestedEvent] = []
    @State private var usedModel = false
    @State private var dismissed = false
    @State private var reviewing = false
    @State private var added: (count: Int, first: Date)?

    var body: some View {
        VStack(spacing: 0) {
            if let code {
                banner {
                    Image(systemName: "lock.shield").foregroundStyle(.blue)
                    Text("Verification code")
                    Text(code).font(.system(.body, design: .monospaced).weight(.semibold)).textSelection(.enabled)
                    Spacer()
                    Button(copied ? "Copied" : "Copy Code") { copy(code) }
                        .keyboardShortcut("c", modifiers: [.command, .shift])
                        .help("Copy the code (⇧⌘C)")
                }
            }
            if let added {
                banner {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(added.count == 1 ? "Added 1 event to Calendar." : "Added \(added.count) events to Calendar.")
                    Spacer()
                    Button("Show in Calendar") { calendar.show(added.first) }
                }
            } else if !events.isEmpty, !dismissed {
                banner {
                    Image(systemName: usedModel ? "apple.intelligence" : "calendar.badge.plus").foregroundStyle(.purple)
                    Text(headline).lineLimit(1)
                    Spacer()
                    Button("Add to Calendar…") { reviewing = true }
                    Button { dismissed = true } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help("Hide")
                }
            }
        }
        .task(id: messageKey) { await analyze() }
        .sheet(isPresented: $reviewing) {
            AddEventsSheet(events: events, subject: summary.subject, sender: summary.from.display) { count, first in
                added = (count, first)
            }
        }
    }

    private var headline: String {
        let what = events.count == 1 ? "1 event" : "\(events.count) events"
        let first = events[0]
        let when = first.isAllDay
            ? first.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            : first.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
        let lead = usedModel ? "Apple Intelligence found \(what)" : "Found \(what)"
        return "\(lead): \(first.title), \(when)\(events.count > 1 ? "…" : "")"
    }

    @ViewBuilder
    private func banner<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) { content() }
            .font(.callout)
            .padding(.horizontal, 18)
            .padding(.vertical, 7)
            .background(.bar)
        Divider()
    }

    private func copy(_ code: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            copied = false
        }
    }

    private func analyze() async {
        let text = messageBody.text?.isEmpty == false
            ? messageBody.text!
            : HTMLEntities.plainText(fromHTML: messageBody.html ?? "")
        code = VerificationCode.find(subject: summary.subject, text: text)
        // Sign-in emails mention dates ("expires on …") but aren't events.
        guard code == nil else { return }
        let found = await MessageInsightsStore.shared.events(
            for: messageKey, subject: summary.subject, sender: summary.from.display, sent: summary.date, text: text)
        guard !Task.isCancelled else { return }
        let today = Calendar.current.startOfDay(for: Date())
        // Only what's still ahead: a past date in an old email isn't something to add.
        events = found.events.filter { $0.end >= today }.map { e in
            var e = e
            e.alreadyInCalendar = calendar.hasEvent(titled: e.title, on: e.start)
            e.include = !e.alreadyInCalendar
            return e
        }
        usedModel = found.usedModel
    }
}

/// Review found events, then add the chosen ones to a calendar.
struct AddEventsSheet: View {
    @Environment(CalendarModel.self) private var calendar
    @Environment(\.dismiss) private var dismiss
    @State var events: [SuggestedEvent]
    let subject: String
    let sender: String
    let onAdded: (Int, Date) -> Void

    @State private var calendarKey: String?
    @State private var saving = false

    private var chosen: [SuggestedEvent] { events.filter(\.include) }

    var body: some View {
        VStack(spacing: 0) {
            Text("Add Events to Calendar")
                .font(.headline)
                .padding(.top, 16).padding(.bottom, 8)
            List {
                ForEach($events) { $event in
                    EventSuggestionRow(event: $event)
                }
            }
            .listStyle(.inset)
            Divider()
            HStack {
                Picker("Calendar:", selection: $calendarKey) {
                    ForEach(calendar.writableCalendars) { ref in
                        Text(calendar.writableCalendars.contains { $0.id != ref.id && $0.name == ref.name }
                             ? "\(ref.name) (\(ref.accountID))" : ref.name)
                            .tag(Optional(ref.id))
                    }
                }
                .frame(maxWidth: 300)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(chosen.count == 1 ? "Add 1 Event" : "Add \(chosen.count) Events") { Task { await add() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty || calendarKey == nil || saving)
            }
            .padding(14)
        }
        .frame(width: 600, height: 520)
        .onAppear { calendarKey = calendarKey ?? calendar.defaultCalendarKey }
        .overlay {
            if calendar.writableCalendars.isEmpty {
                ContentUnavailableView("No Calendars", systemImage: "calendar",
                                       description: Text("Calendars are still loading, or there's none you can add events to."))
                    .background(.background)
            }
        }
    }

    private func add() async {
        guard let key = calendarKey else { return }
        saving = true
        defer { saving = false }
        let picked = chosen
        let notes = "From “\(subject)”" + (sender.isEmpty ? "" : ", sent by \(sender)") + "."
        let count = await calendar.add(picked, to: key, notes: notes)
        if count > 0 { onAdded(count, picked[0].start) }
        if count == picked.count { dismiss() }
    }
}

private struct EventSuggestionRow: View {
    @Binding var event: SuggestedEvent

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: $event.include).labelsHidden().padding(.top, 3)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    TextField("Title", text: $event.title)
                        .textFieldStyle(.roundedBorder)
                        .font(.body.weight(.medium))
                    if event.alreadyInCalendar {
                        Text("Already in Calendar").font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 8) {
                    DatePicker("", selection: startBinding, displayedComponents: event.isAllDay ? [.date] : [.date, .hourAndMinute])
                        .labelsHidden()
                    Text("to").foregroundStyle(.secondary)
                    DatePicker("", selection: $event.end, in: event.start..., displayedComponents: event.isAllDay ? [.date] : [.date, .hourAndMinute])
                        .labelsHidden()
                    Toggle("All-day", isOn: allDayBinding).toggleStyle(.checkbox)
                }
                TextField("Location", text: $event.location)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout)
                if !event.context.isEmpty {
                    Text(event.context)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                        .help(event.context)
                }
            }
        }
        .padding(.vertical, 4)
        .opacity(event.include ? 1 : 0.55)
    }

    /// Moving the start keeps the event's length.
    private var startBinding: Binding<Date> {
        Binding {
            event.start
        } set: { new in
            let length = event.end.timeIntervalSince(event.start)
            event.start = new
            event.end = new.addingTimeInterval(max(length, 0))
        }
    }

    private var allDayBinding: Binding<Bool> {
        Binding {
            event.isAllDay
        } set: { allDay in
            let cal = Calendar.current
            if allDay {
                event.start = cal.startOfDay(for: event.start)
                event.end = max(cal.startOfDay(for: event.end), event.start)
            } else {
                event.start = cal.date(bySettingHour: 9, minute: 0, second: 0, of: event.start)!
                event.end = event.start.addingTimeInterval(3600)
            }
            event.isAllDay = allDay
        }
    }
}
