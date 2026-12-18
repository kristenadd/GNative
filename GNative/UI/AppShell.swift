import SwiftUI

/// The three parts of the app, switched from the bottom of the sidebar.
enum AppSection: String, CaseIterable, Identifiable {
    case mail, calendar, contacts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mail: "Mail"
        case .calendar: "Calendar"
        case .contacts: "Contacts"
        }
    }

    var systemImage: String {
        switch self {
        case .mail: "envelope"
        case .calendar: "calendar"
        case .contacts: "person.crop.circle"
        }
    }

    var selectedImage: String {
        switch self {
        case .mail: "envelope.fill"
        case .calendar: "calendar"
        case .contacts: "person.crop.circle.fill"
        }
    }

    var shortcut: KeyEquivalent {
        switch self {
        case .mail: "1"
        case .calendar: "2"
        case .contacts: "3"
        }
    }

    static let storageKey = "app.section"
}

/// Section buttons and the sync status dot, pinned to the bottom of every sidebar.
struct SidebarBottomBar: View {
    @AppStorage(AppSection.storageKey) private var section: AppSection = .mail

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppSection.allCases) { item in
                SectionButton(item: item, isSelected: section == item) { section = item }
            }
            Spacer(minLength: 8)
            StatusDot()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

private struct SectionButton: View {
    let item: AppSection
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: isSelected ? item.selectedImage : item.systemImage)
                .font(.system(size: 15))
                .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 34, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isSelected ? Color.accentColor.opacity(0.15) : (hovering ? Color.primary.opacity(0.07) : .clear))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(item.title) (⌥⌘\(String(item.shortcut.character)))")
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Green when push is connected, yellow while connecting or checking on a timer, red when
/// something needs attention. The tooltip says which.
struct StatusDot: View {
    @Environment(MailModel.self) private var model
    @Environment(CalendarModel.self) private var calendar
    @Environment(ContactsModel.self) private var contacts

    var body: some View {
        let status = SyncStatus.current(mail: model, calendar: calendar, contacts: contacts)
        Circle()
            .fill(status.color)
            .frame(width: 9, height: 9)
            .overlay(Circle().stroke(.black.opacity(0.12), lineWidth: 0.5))
            .padding(6)
            .contentShape(Rectangle())
            .help(status.detail)
            .accessibilityLabel(status.detail)
    }
}

struct SyncStatus {
    enum Level { case good, waiting, problem }
    var level: Level
    var detail: String

    var color: Color {
        switch level {
        case .good: .green
        case .waiting: .yellow
        case .problem: .red
        }
    }

    @MainActor
    static func current(mail: MailModel, calendar: CalendarModel, contacts: ContactsModel) -> SyncStatus {
        var lines: [String] = []
        var level = Level.good

        switch mail.push.state {
        case .listening:
            lines.append("Push connected: new mail arrives right away.")
        case .connecting:
            level = .waiting
            lines.append("Connecting push…")
        case .failed(let message):
            level = .problem
            lines.append("Push unavailable: \(message)")
        case .off:
            level = .waiting
            let minutes = Int(mail.push.pollInterval / 60)
            lines.append("Push is off. Checking for mail every \(minutes == 1 ? "minute" : "\(minutes) minutes").")
        }

        for account in mail.accounts {
            if account.needsReauth {
                level = .problem
                lines.append("\(account.email): sign in again to keep syncing.")
            } else if let error = account.lastError {
                level = .problem
                lines.append("\(account.email): \(error)")
            }
        }
        for problem in calendar.problems.values.sorted(by: { $0.account < $1.account }) {
            if level == .good { level = .waiting }
            lines.append("Calendar, \(problem.account): \(problem.message)")
        }
        for problem in contacts.problems.values.sorted(by: { $0.account < $1.account }) {
            if level == .good { level = .waiting }
            lines.append("Contacts, \(problem.account): \(problem.message)")
        }

        if mail.activeSyncs > 0 {
            lines.append("Checking for mail…")
        } else if let last = mail.accounts.compactMap(\.lastSync).max() {
            lines.append("Mail updated \(last.formatted(.relative(presentation: .named))).")
        }
        return SyncStatus(level: level, detail: lines.joined(separator: "\n"))
    }
}
