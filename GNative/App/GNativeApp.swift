import SwiftUI
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var onNotificationClick: ((String) -> Void)?

    private var clickMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            Self.focusClickedList(event)
            return event
        }
    }

    /// A click on a list row gives that list the keyboard focus, as in Mail. SwiftUI's draggable
    /// rows swallow the click when the row is already selected, so after selecting text in a
    /// message, clicking the list again left focus in the message and Delete did nothing.
    private static func focusClickedList(_ event: NSEvent) {
        guard let window = event.window, let content = window.contentView,
              let frame = content.superview else { return }
        var view = content.hitTest(frame.convert(event.locationInWindow, from: nil))
        // Leave clicks in editable fields (e.g. renaming a folder) alone.
        if view is NSTextView { return }
        if let field = view as? NSTextField, field.isEditable { return }
        while let v = view, !(v is NSTableView) { view = v.superview }
        guard let table = view as? NSTableView, table.acceptsFirstResponder else { return }
        if let responder = window.firstResponder as? NSView, responder.isDescendant(of: table) { return }
        window.makeFirstResponder(table)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if let key = response.notification.request.content.userInfo["key"] as? String {
            await MainActor.run { onNotificationClick?(key) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { true }
}

@main
struct GNativeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = MailModel()
    @State private var calendar = CalendarModel()
    @State private var contacts = ContactsModel()
    private let updater = Updater.shared // starts Sparkle's scheduled update checks

    var body: some Scene {
        Window("GNative", id: "main") {
            MainWindow()
                .environment(model).environment(calendar).environment(contacts)
                .task {
                    delegate.onNotificationClick = { [model] key in
                        if let k = MessageKey.split(key) {
                            model.selectedMailbox = MailboxRef(accountID: k.account, labelID: "INBOX")
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 100_000_000)
                                model.selection = [key]
                            }
                        }
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    // Unit tests launch the app as their host; don't touch real accounts then.
                    guard NSClassFromString("XCTestCase") == nil else { return }
                    model.contacts = contacts
                    model.calendar = calendar
                    calendar.attach(model)
                    contacts.attach(model)
                    model.startIfNeeded()
                    calendar.startIfNeeded()
                    contacts.startIfNeeded()
                }
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            MailCommands(model: model, calendar: calendar, contacts: contacts)
            FindCommands()
            SectionCommands(calendar: calendar)
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updater)
            }
        }

        WindowGroup("New Message", id: "compose", for: UUID.self) { $id in
            if let id {
                ComposeView(draftID: id).environment(model).environment(calendar).environment(contacts)
            }
        }
        .defaultSize(width: 680, height: 560)

        WindowGroup("Message", id: "message", for: String.self) { $key in
            if let key {
                MessageWindowView(messageKey: key).environment(model).environment(calendar).environment(contacts)
            }
        }
        .defaultSize(width: 800, height: 700)

        Settings {
            SettingsView().environment(model).environment(calendar).environment(contacts)
        }
    }
}

struct MailCommands: Commands {
    let model: MailModel
    let calendar: CalendarModel
    let contacts: ContactsModel
    @AppStorage(AppSection.storageKey) private var section: AppSection = .mail
    @Environment(\.openWindow) private var openWindow

    private var single: String? { model.selection.count == 1 ? model.selection.first : nil }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            switch section {
            case .mail:
                Button("New Message") { openWindow(id: "compose", value: model.newDraft()) }
                    .keyboardShortcut("n")
            case .calendar:
                Button("New Event") { calendar.newEvent() }
                    .keyboardShortcut("n")
                Button("New Message") { openWindow(id: "compose", value: model.newDraft()) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            case .contacts:
                Button("New Contact") { contacts.newContact() }
                    .keyboardShortcut("n")
                Button("New Message") { openWindow(id: "compose", value: model.newDraft()) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            Button("Add Account…") { Task { await model.addAccount() } }
                .disabled(!OAuthConfig.isConfigured)
        }
        CommandMenu("Mailbox") {
            Button("Get All New Mail") { Task { await model.getMail() } }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            ForEach(Array(["INBOX", "STARRED", "DRAFT", "SENT", MailboxID.allMail, "SPAM", "TRASH"].enumerated()), id: \.offset) { i, label in
                Button("Go to \(MailboxTreeBuilder.displayName(forLabelID: label) ?? label)") {
                    let accountID = model.selectedMailbox?.accountID ?? (model.accounts.count == 1 ? model.accounts.first?.id : nil)
                    if accountID == nil && !["INBOX", "STARRED", "DRAFT", "SENT"].contains(label) {
                        model.selectedMailbox = MailboxRef(accountID: model.accounts.first?.id, labelID: label)
                    } else {
                        model.selectedMailbox = MailboxRef(accountID: accountID, labelID: label)
                    }
                }
                .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)
            }
        }
        CommandMenu("Message") {
            Button("Reply") { reply(all: false) }.keyboardShortcut("r").disabled(single == nil)
            Button("Reply All") { reply(all: true) }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(single == nil)
            Button("Forward") {
                guard let key = single else { return }
                Task { if let id = await model.forwardDraft(of: key) { openWindow(id: "compose", value: id) } }
            }
            .keyboardShortcut("f", modifiers: [.command, .shift]).disabled(single == nil)
            Divider()
            Button("Mark as Read/Unread") { model.toggleRead() }.keyboardShortcut("u", modifiers: [.command, .shift]).disabled(model.selection.isEmpty)
            Button("Star/Unstar") { model.toggleStar() }.keyboardShortcut("l", modifiers: [.command, .shift]).disabled(model.selection.isEmpty)
            Divider()
            Button("Archive") { model.archive() }.keyboardShortcut("a", modifiers: [.command, .control]).disabled(model.selection.isEmpty)
            Button("Move to Junk") { model.junk() }.keyboardShortcut("j", modifiers: [.command, .shift]).disabled(model.selection.isEmpty)
            Button("Delete") { model.trash() }.keyboardShortcut(.delete, modifiers: .command).disabled(model.selection.isEmpty)
        }
    }

    private func reply(all: Bool) {
        guard let key = single else { return }
        Task { if let id = await model.replyDraft(to: key, all: all) { openWindow(id: "compose", value: id) } }
    }
}

struct CheckForUpdatesButton: View {
    @ObservedObject var updater: Updater

    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!updater.canCheckForUpdates)
    }
}

/// View-menu commands to switch between Mail, Calendar and Contacts, and calendar views.
struct SectionCommands: Commands {
    let calendar: CalendarModel
    @AppStorage(AppSection.storageKey) private var section: AppSection = .mail

    var body: some Commands {
        CommandGroup(before: .sidebar) {
            ForEach(AppSection.allCases) { item in
                Button(item.title) { section = item }
                    .keyboardShortcut(item.shortcut, modifiers: [.command, .option])
            }
            Divider()
            if section == .calendar {
                ForEach(Array(CalendarModel.Mode.allCases.enumerated()), id: \.element) { index, mode in
                    Button(mode.title) { calendar.mode = mode }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                }
                Button("Go to Today") { calendar.goToday() }
                    .keyboardShortcut("t", modifiers: .command)
                Divider()
            }
        }
    }
}
