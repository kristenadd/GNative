import SwiftUI

/// Calendar: a sidebar with a month picker and calendar toggles, and Day, Week or Month views.
struct CalendarSection: View {
    @Environment(CalendarModel.self) private var calendar
    @Environment(MailModel.self) private var mail

    var body: some View {
        @Bindable var calendar = calendar
        NavigationSplitView {
            CalendarSidebar()
                .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 320)
        } detail: {
            VStack(spacing: 0) {
                AccessBanner(problems: calendar.problems.values.sorted { $0.account < $1.account }) {
                    Task { await calendar.reloadCalendars() }
                }
                if calendar.isSearching {
                    CalendarSearchResults()
                } else {
                    CalendarHeader()
                    Divider()
                    switch calendar.mode {
                    case .day: TimeGridView(dayCount: 1)
                    case .week: TimeGridView(dayCount: 7)
                    case .month: MonthView()
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
        .navigationTitle("Calendar")
        .searchable(text: $calendar.searchText, placement: .toolbar, prompt: "Search Events")
        .onChange(of: calendar.searchText) { calendar.searchChanged() }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { calendar.newEvent() } label: { Label("New Event", systemImage: "plus") }
                    .help("New event (⌘N)")
            }
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $calendar.mode) {
                    ForEach(CalendarModel.Mode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)
                .help("Day ⌘1, Week ⌘2, Month ⌘3")
            }
        }
        .sheet(item: $calendar.editing) { draft in
            EventEditor(draft: draft)
        }
        .alert("Calendar", isPresented: Binding(get: { calendar.errorMessage != nil }, set: { if !$0 { calendar.errorMessage = nil } })) {
            Button("OK") { calendar.errorMessage = nil }
        } message: {
            Text(calendar.errorMessage ?? "")
        }
        .onAppear { calendar.startIfNeeded() }
    }
}

/// "December 2026" with Today and arrows, like Calendar's header.
struct CalendarHeader: View {
    @Environment(CalendarModel.self) private var calendar

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(calendar.title)
                .font(.system(size: 24, weight: .bold))
            if calendar.isLoading {
                ProgressView().controlSize(.small).padding(.leading, 4)
            }
            Spacer()
            HStack(spacing: 4) {
                Button { calendar.step(-1) } label: { Image(systemName: "chevron.left") }
                    .help("Previous")
                Button("Today") { calendar.goToday() }
                    .help("Go to today (⌘T)")
                Button { calendar.step(1) } label: { Image(systemName: "chevron.right") }
                    .help("Next")
            }
            .controlSize(.regular)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }
}

struct CalendarSidebar: View {
    @Environment(CalendarModel.self) private var calendar
    @Environment(MailModel.self) private var mail

    var body: some View {
        @Bindable var calendar = calendar
        VStack(spacing: 0) {
            List {
                ForEach(mail.accounts) { account in
                    let refs = calendar.calendars.filter { $0.accountID == account.id }
                    if !refs.isEmpty {
                        Section(account.email) {
                            ForEach(refs) { ref in
                                CalendarToggleRow(ref: ref)
                            }
                        }
                    }
                }
                if calendar.calendars.isEmpty && calendar.problems.isEmpty {
                    Text("Loading calendars…").foregroundStyle(.secondary)
                }
            }
            .listStyle(.sidebar)
            Divider().padding(.horizontal, 10)
            MiniMonthView()
        }
        .safeAreaInset(edge: .bottom) { SidebarBottomBar() }
    }
}

struct CalendarToggleRow: View {
    @Environment(CalendarModel.self) private var calendar
    let ref: CalendarRef

    var body: some View {
        let shown = !calendar.hiddenCalendars.contains(ref.id)
        Button {
            if shown { calendar.hiddenCalendars.insert(ref.id) } else { calendar.hiddenCalendars.remove(ref.id) }
        } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .fill(shown ? (Color(hex: ref.colorHex) ?? .blue) : .clear)
                    .overlay(RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .stroke(Color(hex: ref.colorHex) ?? .blue, lineWidth: 1.5))
                    .overlay {
                        if shown { Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(.white) }
                    }
                    .frame(width: 14, height: 14)
                Text(ref.name).lineLimit(1)
                Spacer()
                if !ref.canEdit {
                    Image(systemName: "eye").font(.caption2).foregroundStyle(.tertiary).help("Read only")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(shown ? "Hide \(ref.name)" : "Show \(ref.name)")
    }
}

/// Search results across visible calendars, by date.
struct CalendarSearchResults: View {
    @Environment(CalendarModel.self) private var calendar

    var body: some View {
        let groups = Dictionary(grouping: calendar.searchResults) { Calendar.current.startOfDay(for: $0.start) }
        let days = groups.keys.sorted()
        List {
            if days.isEmpty {
                Text("No events found").foregroundStyle(.secondary)
            }
            ForEach(days, id: \.self) { day in
                Section(day.formatted(date: .complete, time: .omitted)) {
                    ForEach(groups[day] ?? []) { event in
                        Button {
                            calendar.searchText = ""
                            calendar.searchResults = []
                            calendar.focusDate = event.start
                            calendar.selectedEventID = event.id
                        } label: {
                            HStack(spacing: 10) {
                                Circle().fill(Color(hex: calendar.colorHex(for: event)) ?? .blue).frame(width: 8, height: 8)
                                Text(event.title).fontWeight(.medium)
                                Spacer()
                                Text(EventFormat.timeRange(event)).foregroundStyle(.secondary).monospacedDigit()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

enum EventFormat {
    static func timeRange(_ event: CalEvent) -> String {
        if event.isAllDay { return "All day" }
        let f = DateIntervalFormatter()
        f.dateStyle = Calendar.current.isDate(event.start, inSameDayAs: event.end) ? .none : .medium
        f.timeStyle = .short
        return f.string(from: event.start, to: event.end)
    }

    static func full(_ event: CalEvent) -> String {
        let f = DateIntervalFormatter()
        if event.isAllDay {
            f.dateStyle = .full
            f.timeStyle = .none
            let last = Calendar.current.date(byAdding: .day, value: -1, to: event.end) ?? event.start
            return Calendar.current.isDate(event.start, inSameDayAs: last)
                ? event.start.formatted(date: .complete, time: .omitted) + ", all day"
                : f.string(from: event.start, to: last)
        }
        f.dateStyle = .full
        f.timeStyle = .short
        return f.string(from: event.start, to: event.end)
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}
