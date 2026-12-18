import SwiftUI

/// Day (1 column) or Week (7 columns): an all-day row above a scrolling 24-hour grid.
struct TimeGridView: View {
    @Environment(CalendarModel.self) private var calendar
    let dayCount: Int

    static let hourHeight: CGFloat = 48
    static let gutter: CGFloat = 56

    private var days: [Date] {
        let cal = Calendar.current
        let first = dayCount == 1 ? cal.startOfDay(for: calendar.focusDate) : calendar.startOfWeek(calendar.focusDate)
        return (0..<dayCount).compactMap { cal.date(byAdding: .day, value: $0, to: first) }
    }

    var body: some View {
        let days = days
        VStack(spacing: 0) {
            if dayCount > 1 {
                HStack(spacing: 0) {
                    Color.clear.frame(width: Self.gutter, height: 1)
                    ForEach(days, id: \.self) { day in
                        DayColumnHeader(day: day)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, 4)
            }
            AllDayRow(days: days)
            Divider()
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    ZStack(alignment: .topLeading) {
                        HourLines()
                        HStack(spacing: 0) {
                            Color.clear.frame(width: Self.gutter)
                            ForEach(days, id: \.self) { day in
                                DayColumn(day: day, dayCount: dayCount)
                                    .frame(maxWidth: .infinity)
                                    .overlay(alignment: .leading) { Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 0.5) }
                            }
                        }
                        NowLine(days: days)
                        // Scroll anchors for each hour.
                        VStack(spacing: 0) {
                            ForEach(0..<24, id: \.self) { hour in
                                Color.clear.frame(height: Self.hourHeight).id(hour)
                            }
                        }
                        .allowsHitTesting(false)
                    }
                    .frame(height: Self.hourHeight * 24)
                }
                .onAppear { scrollToStart(proxy) }
                .onChange(of: calendar.focusDate) { scrollToStart(proxy) }
            }
        }
    }

    private func scrollToStart(_ proxy: ScrollViewProxy) {
        let cal = Calendar.current
        let showsToday = days.contains { cal.isDateInToday($0) }
        let hour = showsToday ? max(0, cal.component(.hour, from: Date()) - 2) : 7
        DispatchQueue.main.async { proxy.scrollTo(min(hour, 16), anchor: .top) }
    }
}

struct DayColumnHeader: View {
    @Environment(CalendarModel.self) private var calendar
    let day: Date

    var body: some View {
        let isToday = Calendar.current.isDateInToday(day)
        HStack(spacing: 4) {
            Text(day.formatted(.dateTime.weekday(.abbreviated)))
                .foregroundStyle(.secondary)
            Text(day.formatted(.dateTime.day()))
                .fontWeight(isToday ? .semibold : .regular)
                .foregroundStyle(isToday ? .white : .primary)
                .padding(.horizontal, isToday ? 6 : 0)
                .padding(.vertical, 1)
                .background { if isToday { Capsule().fill(.red) } }
        }
        .font(.system(size: 13))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            calendar.focusDate = day
            calendar.mode = .day
        }
        .help("Double-click to show this day")
    }
}

/// Hour labels and lines, behind the columns.
private struct HourLines: View {
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                HStack(alignment: .top, spacing: 6) {
                    Text(hour == 0 ? "" : label(hour))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .frame(width: TimeGridView.gutter - 8, alignment: .trailing)
                        .offset(y: -6)
                    Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5)
                }
                .frame(height: TimeGridView.hourHeight, alignment: .top)
            }
        }
    }

    private func label(_ hour: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()
        return date.formatted(.dateTime.hour())
    }
}

/// The red current-time line across today's column.
private struct NowLine: View {
    let days: [Date]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            GeometryReader { geo in
                let cal = Calendar.current
                if let index = days.firstIndex(where: { cal.isDate($0, inSameDayAs: context.date) }) {
                    let columnWidth = (geo.size.width - TimeGridView.gutter) / CGFloat(days.count)
                    let minutes = CGFloat(cal.component(.hour, from: context.date) * 60 + cal.component(.minute, from: context.date))
                    let y = minutes / 60 * TimeGridView.hourHeight
                    let x = TimeGridView.gutter + columnWidth * CGFloat(index)
                    Rectangle().fill(.red).frame(width: columnWidth, height: 1.5).offset(x: x, y: y)
                    Circle().fill(.red).frame(width: 8, height: 8).offset(x: x - 4, y: y - 3.25)
                    Text(context.date.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.red)
                        .frame(width: TimeGridView.gutter - 8, alignment: .trailing)
                        .background(Color(nsColor: .textBackgroundColor))
                        .offset(y: y - 7)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// All-day and multi-day events for each column.
private struct AllDayRow: View {
    @Environment(CalendarModel.self) private var calendar
    let days: [Date]

    var body: some View {
        let perDay = days.map { day in calendar.events(on: day).filter(\.isAllDay) }
        let rows = min(perDay.map(\.count).max() ?? 0, 4)
        HStack(alignment: .top, spacing: 0) {
            Text("all-day")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .frame(width: TimeGridView.gutter - 8, alignment: .trailing)
                .padding(.trailing, 8)
                .padding(.top, 4)
            ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                VStack(spacing: 2) {
                    ForEach(perDay[index].prefix(4)) { event in
                        EventChip(event: event, day: day)
                    }
                }
                .padding(2)
                .frame(maxWidth: .infinity, minHeight: CGFloat(max(rows, 1)) * 20 + 4, alignment: .top)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { calendar.newEvent(at: day, allDay: true) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// One day's timed events, laid out side by side where they overlap.
private struct DayColumn: View {
    @Environment(CalendarModel.self) private var calendar
    let day: Date
    let dayCount: Int

    var body: some View {
        GeometryReader { geo in
            let placed = Self.layout(calendar.events(on: day).filter { !$0.isAllDay }, day: day)
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2, coordinateSpace: .local) { point in
                        calendar.newEvent(at: time(at: point.y))
                    }
                    .onTapGesture { calendar.selectedEventID = nil }
                ForEach(placed, id: \.event.id) { item in
                    let width = geo.size.width / CGFloat(item.columns)
                    EventBlock(event: item.event, day: day, height: item.height, columnWidth: geo.size.width, dayCount: dayCount)
                        .frame(width: max(width - 2, 10), height: item.height)
                        .offset(x: width * CGFloat(item.column) + 1, y: item.top)
                }
            }
        }
    }

    private func time(at y: CGFloat) -> Date {
        let minutes = Int((y / TimeGridView.hourHeight * 60) / 30) * 30
        return Calendar.current.date(byAdding: .minute, value: minutes, to: Calendar.current.startOfDay(for: day)) ?? day
    }

    struct Placed {
        let event: CalEvent
        let top: CGFloat
        let height: CGFloat
        var column = 0
        var columns = 1
    }

    /// Greedy column assignment within clusters of overlapping events.
    static func layout(_ events: [CalEvent], day: Date) -> [Placed] {
        let cal = Calendar.current
        let dayStart = cal.startOfDay(for: day)
        let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart)!
        let sorted = events.sorted { ($0.start, $1.end) < ($1.start, $0.end) }
        var result: [Placed] = []
        var cluster: [Int] = []
        var columnEnds: [Date] = []
        var clusterEnd = Date.distantPast

        func closeCluster() {
            for i in cluster { result[i].columns = max(columnEnds.count, 1) }
            cluster = []
            columnEnds = []
        }

        for event in sorted {
            let start = max(event.start, dayStart)
            let end = min(max(event.end, event.start.addingTimeInterval(15 * 60)), dayEnd)
            if start >= clusterEnd { closeCluster() }
            let top = CGFloat(start.timeIntervalSince(dayStart) / 3600) * TimeGridView.hourHeight
            let height = max(CGFloat(end.timeIntervalSince(start) / 3600) * TimeGridView.hourHeight, 18)
            var placed = Placed(event: event, top: top, height: height)
            if let column = columnEnds.firstIndex(where: { $0 <= start }) {
                placed.column = column
                columnEnds[column] = end
            } else {
                placed.column = columnEnds.count
                columnEnds.append(end)
            }
            clusterEnd = max(clusterEnd, end)
            cluster.append(result.count)
            result.append(placed)
        }
        closeCluster()
        return result
    }
}

/// A timed event in the grid. Click to see details, double-click to edit, drag to move.
private struct EventBlock: View {
    @Environment(CalendarModel.self) private var calendar
    let event: CalEvent
    let day: Date
    let height: CGFloat
    let columnWidth: CGFloat
    let dayCount: Int
    @State private var drag: CGSize = .zero

    private var canMove: Bool { calendar.calendar(event.calendarKey)?.canEdit == true }

    var body: some View {
        let color = Color(hex: calendar.colorHex(for: event)) ?? .blue
        let selected = calendar.selectedEventID == event.id
        let declined = event.event.selfAttendee?.responseStatus == "declined"
        VStack(alignment: .leading, spacing: 1) {
            Text(event.title)
                .font(.system(size: 11, weight: .semibold))
                .strikethrough(declined)
                .lineLimit(height > 34 ? 2 : 1)
            if height > 30 {
                Text(EventFormat.time(event.start) + (event.event.location.map { " · \($0)" } ?? ""))
                    .font(.system(size: 10))
                    .lineLimit(1)
                    .opacity(0.85)
            }
        }
        .foregroundStyle(selected ? .white : color.eventText)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(selected ? color : color.opacity(declined ? 0.08 : 0.22))
        )
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 3).padding(.vertical, 2)
        }
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .offset(drag)
        .zIndex(drag == .zero ? 0 : 1)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if canMove { calendar.edit(event) } }
        .onTapGesture { calendar.select(event, on: day) }
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { value in
                    guard canMove else { return }
                    let step = TimeGridView.hourHeight / 4
                    let dx = dayCount > 1 ? (value.translation.width / columnWidth).rounded() * columnWidth : 0
                    drag = CGSize(width: dx, height: (value.translation.height / step).rounded() * step)
                }
                .onEnded { _ in
                    guard canMove, drag != .zero else { drag = .zero; return }
                    let minutes = Int((drag.height / TimeGridView.hourHeight * 60).rounded())
                    let days = dayCount > 1 ? Int((drag.width / columnWidth).rounded()) : 0
                    let cal = Calendar.current
                    var start = cal.date(byAdding: .minute, value: minutes, to: event.start) ?? event.start
                    start = cal.date(byAdding: .day, value: days, to: start) ?? start
                    drag = .zero
                    Task { await calendar.move(event, toStart: start) }
                }
        )
        .popover(isPresented: calendar.popoverBinding(for: event, on: day, enabled: drag == .zero), arrowEdge: .trailing) {
            EventDetailView(event: event)
        }
        .help(event.title)
    }
}

/// An all-day event, or an event in Month view.
struct EventChip: View {
    @Environment(CalendarModel.self) private var calendar
    let event: CalEvent
    let day: Date
    var compact = false

    var body: some View {
        let color = Color(hex: calendar.colorHex(for: event)) ?? .blue
        let selected = calendar.selectedEventID == event.id
        HStack(spacing: 4) {
            if !event.isAllDay {
                Circle().fill(color).frame(width: 6, height: 6)
            }
            Text(event.title).lineLimit(1)
            Spacer(minLength: 0)
            if !event.isAllDay && compact {
                Text(EventFormat.time(event.start)).foregroundStyle(selected ? Color.white.opacity(0.85) : .secondary)
            }
        }
        .font(.system(size: 11, weight: event.isAllDay ? .medium : .regular))
        .foregroundStyle(selected ? .white : (event.isAllDay ? color.eventText : .primary))
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(selected ? color : (event.isAllDay ? color.opacity(0.22) : .clear))
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if calendar.calendar(event.calendarKey)?.canEdit == true { calendar.edit(event) } }
        .onTapGesture { calendar.select(event, on: day) }
        .popover(isPresented: calendar.popoverBinding(for: event, on: day), arrowEdge: .trailing) {
            EventDetailView(event: event)
        }
        .help(event.title)
    }
}

extension Color {
    /// Text drawn on a light tint of an event color: darker in light mode, lighter in dark mode.
    var eventText: Color {
        let base = NSColor(self)
        return Color(nsColor: NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return base.blended(withFraction: dark ? 0.45 : 0.45, of: dark ? .white : .black) ?? base
        })
    }
}
