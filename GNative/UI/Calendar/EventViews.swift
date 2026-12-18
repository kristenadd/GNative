import SwiftUI

/// The details popover for an event: when, where, guests, your response, and actions.
struct EventDetailView: View {
    @Environment(CalendarModel.self) private var calendar
    @Environment(\.openURL) private var openURL
    let event: CalEvent
    @State private var confirmDelete = false

    private var ref: CalendarRef? { calendar.calendar(event.calendarKey) }
    private var current: CalEvent { calendar.events.first { $0.id == event.id } ?? event }

    var body: some View {
        let event = current
        let color = Color(hex: calendar.colorHex(for: event)) ?? .blue
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4, height: 22)
                Text(event.title)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let location = event.event.location, !location.isEmpty {
                if let url = URL(string: location), url.scheme?.hasPrefix("http") == true {
                    Link(destination: url) { Label(location, systemImage: "link").lineLimit(2) }
                } else {
                    Button {
                        var comps = URLComponents(string: "http://maps.apple.com/")!
                        comps.queryItems = [URLQueryItem(name: "q", value: location)]
                        if let url = comps.url { openURL(url) }
                    } label: {
                        Label(location, systemImage: "mappin.and.ellipse").lineLimit(2).multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.link)
                    .help("Open in Maps")
                }
            }
            Label(EventFormat.full(event), systemImage: "clock")
                .fixedSize(horizontal: false, vertical: true)
            if event.isRecurring {
                Label("Repeats", systemImage: "repeat").foregroundStyle(.secondary)
            }
            if let ref {
                HStack(spacing: 6) {
                    Circle().fill(Color(hex: ref.colorHex) ?? .blue).frame(width: 9, height: 9)
                    Text(ref.name)
                    if ref.name != ref.accountID {
                        Text(ref.accountID).foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
            }
            if let video = event.event.videoURL {
                Button {
                    openURL(video)
                } label: {
                    Label("Join \(event.event.conferenceData?.conferenceSolution?.name ?? "Video Call")", systemImage: "video.fill")
                }
                .buttonStyle(.borderedProminent)
            }

            let guests = (event.event.attendees ?? []).filter { $0.resource != true }
            if !guests.isEmpty {
                Divider()
                Text("\(guests.count) guest\(guests.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(guests.prefix(8), id: \.self) { guest in
                        HStack(spacing: 6) {
                            responseIcon(guest.responseStatus)
                            Text(guest.name + (guest.isSelf == true ? " (you)" : "")).lineLimit(1)
                            if guest.organizer == true { Text("organizer").font(.caption).foregroundStyle(.secondary) }
                        }
                        .font(.callout)
                    }
                    if guests.count > 8 {
                        Text("and \(guests.count - 8) more").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if event.canRespond {
                HStack {
                    Text("Going?").foregroundStyle(.secondary)
                    Picker("Going?", selection: Binding(
                        get: { event.event.selfAttendee?.responseStatus ?? "needsAction" },
                        set: { status in Task { await calendar.respond(event, status: status) } }
                    )) {
                        Text("Yes").tag("accepted")
                        Text("Maybe").tag("tentative")
                        Text("No").tag("declined")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }

            if let notes = event.event.description, !notes.isEmpty {
                Divider()
                Text(HTMLEntities.plainText(fromHTML: notes))
                    .font(.callout)
                    .lineLimit(10)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            HStack {
                if ref?.canEdit == true {
                    Button("Edit…") {
                        calendar.selectedAnchor = nil
                        calendar.edit(event)
                    }
                    Button("Delete", role: .destructive) {
                        if event.isRecurring { confirmDelete = true } else { Task { await calendar.delete(event) } }
                    }
                }
                Spacer()
                if let link = event.event.htmlLink.flatMap(URL.init(string:)) {
                    Link("Open in Google Calendar", destination: link).font(.callout)
                }
            }
        }
        .padding(16)
        .frame(width: 330)
        .fixedSize(horizontal: false, vertical: true)
        .confirmationDialog("This is a repeating event.", isPresented: $confirmDelete) {
            Button("Delete Only This Event", role: .destructive) { Task { await calendar.delete(event, applyTo: .thisEvent) } }
            Button("Delete All Events", role: .destructive) { Task { await calendar.delete(event, applyTo: .allEvents) } }
        } message: {
            Text("Do you want to delete only this occurrence, or every occurrence?")
        }
    }

    @ViewBuilder
    private func responseIcon(_ status: String?) -> some View {
        switch status {
        case "accepted": Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case "declined": Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case "tentative": Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange)
        default: Image(systemName: "circle").foregroundStyle(.secondary)
        }
    }
}

/// New or edited event.
struct EventEditor: View {
    @Environment(CalendarModel.self) private var calendar
    @Environment(\.dismiss) private var dismiss
    @State var draft: EventDraft
    @State private var saving = false
    @State private var askScope = false

    private var isRecurringInstance: Bool { draft.existing?.event.recurringEventId != nil }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Title", text: $draft.title, prompt: Text("New Event"))
                    .font(.title3)
                TextField("Location", text: $draft.location, prompt: Text("Add location or video link"))

                Section {
                    Toggle("All-day", isOn: $draft.isAllDay)
                    DatePicker("Starts", selection: Binding(
                        get: { draft.start },
                        set: { newStart in
                            // Keep the length when the start moves.
                            let length = draft.end.timeIntervalSince(draft.start)
                            draft.start = newStart
                            draft.end = newStart.addingTimeInterval(max(length, 0))
                        }
                    ), displayedComponents: draft.isAllDay ? .date : [.date, .hourAndMinute])
                    DatePicker("Ends", selection: $draft.end, in: draft.start..., displayedComponents: draft.isAllDay ? .date : [.date, .hourAndMinute])
                    Picker("Repeat", selection: $draft.repeatRule) {
                        ForEach(EventDraft.Repeat.allCases) { Text($0.title).tag($0) }
                    }
                    .disabled(isRecurringInstance)
                    .help(isRecurringInstance ? "Change how a repeating event repeats in Google Calendar." : "")
                    Picker("Alert", selection: $draft.alertMinutes) {
                        ForEach(EventDraft.alertChoices, id: \.title) { choice in
                            Text(choice.title).tag(choice.minutes)
                        }
                    }
                }

                Section {
                    Picker("Calendar", selection: $draft.calendarKey) {
                        ForEach(calendar.writableCalendars) { ref in
                            Label {
                                Text(ref.name == ref.accountID ? ref.name : "\(ref.name) — \(ref.accountID)")
                            } icon: {
                                Image(systemName: "circle.fill").foregroundStyle(Color(hex: ref.colorHex) ?? .blue)
                            }
                            .tag(ref.id)
                        }
                    }
                    TextField("Invitees", text: $draft.guests, prompt: Text("Email addresses, separated by commas"), axis: .vertical)
                        .lineLimit(1...3)
                    if draft.existing?.event.videoURL == nil {
                        Toggle("Add Google Meet video call", isOn: $draft.addVideoCall)
                    }
                }

                Section("Notes") {
                    TextEditor(text: $draft.notes)
                        .font(.body)
                        .frame(minHeight: 70)
                }
            }
            .formStyle(.grouped)

            HStack {
                if !draft.guestEmails.isEmpty {
                    Text("Guests will be sent an invitation or update.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(draft.existing == nil ? "Add" : "Save") {
                    if isRecurringInstance { askScope = true } else { save(.thisEvent) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(saving)
            }
            .padding(14)
        }
        .frame(width: 480, height: 620)
        .confirmationDialog("This is a repeating event.", isPresented: $askScope) {
            Button("Save for This Event Only") { save(.thisEvent) }
            Button("Save for All Events") { save(.allEvents) }
        } message: {
            Text("Changes to the time only apply to this event.")
        }
    }

    private func save(_ scope: CalendarModel.ApplyTo) {
        saving = true
        Task {
            if draft.title.trimmingCharacters(in: .whitespaces).isEmpty { draft.title = "New Event" }
            let ok = await calendar.save(draft, applyTo: scope)
            saving = false
            if ok { dismiss() }
        }
    }
}
