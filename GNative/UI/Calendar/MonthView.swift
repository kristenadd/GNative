import SwiftUI

/// Six weeks around the focused month, with as many events per day as fit.
struct MonthView: View {
    @Environment(CalendarModel.self) private var calendar

    var body: some View {
        let cal = Calendar.current
        let start = calendar.monthGridStart(calendar.focusDate)
        let days = (0..<42).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
        let month = cal.component(.month, from: calendar.focusDate)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(days.prefix(7), id: \.self) { day in
                    Text(day.formatted(.dateTime.weekday(.abbreviated)))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.trailing, 8)
                }
            }
            .padding(.vertical, 4)
            Divider()
            GeometryReader { geo in
                let rowHeight = geo.size.height / 6
                VStack(spacing: 0) {
                    ForEach(0..<6, id: \.self) { row in
                        HStack(spacing: 0) {
                            ForEach(0..<7, id: \.self) { column in
                                let day = days[row * 7 + column]
                                MonthDayCell(day: day, inMonth: cal.component(.month, from: day) == month, height: rowHeight)
                                    .frame(maxWidth: .infinity)
                                    .overlay(alignment: .trailing) { Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 0.5) }
                            }
                        }
                        .frame(height: rowHeight)
                        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5) }
                    }
                }
            }
        }
    }
}

private struct MonthDayCell: View {
    @Environment(CalendarModel.self) private var calendar
    let day: Date
    let inMonth: Bool
    let height: CGFloat

    var body: some View {
        let events = calendar.events(on: day)
        let isToday = Calendar.current.isDateInToday(day)
        let fit = max(Int((height - 26) / 18), 0)
        let shown = events.count > fit ? max(fit - 1, 0) : fit
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Spacer()
                Text(day.formatted(.dateTime.day()))
                    .font(.system(size: 12, weight: isToday ? .semibold : .regular))
                    .foregroundStyle(isToday ? .white : (inMonth ? .primary : .secondary))
                    .frame(minWidth: 22, minHeight: 20)
                    .background { if isToday { Circle().fill(.red) } }
                    .onTapGesture {
                        calendar.focusDate = day
                        calendar.mode = .day
                    }
                    .help("Show this day")
            }
            ForEach(events.prefix(shown)) { event in
                EventChip(event: event, day: day, compact: true)
            }
            if events.count > shown {
                Button("\(events.count - shown) more") {
                    calendar.focusDate = day
                    calendar.mode = .day
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.leading, 5)
            }
            Spacer(minLength: 0)
        }
        .padding(3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(inMonth ? Color.clear : Color.primary.opacity(0.025))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            let start = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
            calendar.newEvent(at: start)
        }
        .onTapGesture { calendar.selectedEventID = nil; calendar.selectedAnchor = nil }
    }
}
