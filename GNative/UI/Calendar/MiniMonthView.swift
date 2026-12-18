import SwiftUI

/// A full-width month for the sidebar: pick a day to show it; arrows page through months.
struct MiniMonthView: View {
    @Environment(CalendarModel.self) private var calendar
    @State private var shownMonth = Date()

    private let cal = Calendar.current

    var body: some View {
        let monthStart = cal.dateInterval(of: .month, for: shownMonth)?.start ?? shownMonth
        let gridStart = calendar.startOfWeek(monthStart)
        let days = (0..<42).compactMap { cal.date(byAdding: .day, value: $0, to: gridStart) }
        let month = cal.component(.month, from: monthStart)
        let visible = calendar.visibleRange

        VStack(spacing: 6) {
            HStack {
                Button { page(-1) } label: { Image(systemName: "chevron.left") }
                    .help("Previous month")
                Spacer()
                Text(monthStart.formatted(.dateTime.month(.wide).year()))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .onTapGesture(count: 2) { calendar.goToday() }
                Spacer()
                Button { page(1) } label: { Image(systemName: "chevron.right") }
                    .help("Next month")
            }
            .buttonStyle(.plain)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.bottom, 4)

            Grid(horizontalSpacing: 0, verticalSpacing: 2) {
                GridRow {
                    ForEach(days.prefix(7), id: \.self) { day in
                        Text(day.formatted(.dateTime.weekday(.narrow)))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.bottom, 2)
                ForEach(0..<6, id: \.self) { row in
                    GridRow {
                        ForEach(days[(row * 7)..<(row * 7 + 7)], id: \.self) { day in
                            dayCell(day, inMonth: cal.component(.month, from: day) == month, inView: visible.contains(day))
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .onAppear { shownMonth = calendar.focusDate }
        .onChange(of: calendar.focusDate) { shownMonth = calendar.focusDate }
    }

    private func dayCell(_ day: Date, inMonth: Bool, inView: Bool) -> some View {
        let isToday = cal.isDateInToday(day)
        let isFocus = cal.isDate(day, inSameDayAs: calendar.focusDate)
        return Button {
            calendar.focusDate = day
        } label: {
            Text(day.formatted(.dateTime.day()))
                .font(.system(size: 13, weight: isToday ? .bold : .medium))
                .monospacedDigit()
                .foregroundStyle(isToday ? Color.white : (inMonth ? Color.primary.opacity(0.8) : Color.secondary.opacity(0.7)))
                .frame(width: 26, height: 26)
                .background {
                    if isToday {
                        Circle().fill(.red)
                    } else if isFocus {
                        Circle().fill(Color.primary.opacity(0.12))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(inView && calendar.mode != .month ? Color.primary.opacity(0.05) : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func page(_ months: Int) {
        shownMonth = cal.date(byAdding: .month, value: months, to: shownMonth) ?? shownMonth
    }
}
