import SwiftUI
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var onNotificationClick: ((String) -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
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
    private let updater = Updater.shared // starts Sparkle's scheduled update checks

    var body: some Scene {
        Window("GNative", id: "main") {
            MainWindow()
                .environment(model)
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
                    await model.start()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    Task { await model.syncAllIncremental() }
                }
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            MailCommands(model: model)
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updater)
            }
        }

        WindowGroup("New Message", id: "compose", for: UUID.self) { $id in
            if let id {
                ComposeView(draftID: id).environment(model)
            }
        }
        .defaultSize(width: 680, height: 560)

        WindowGroup("Message", id: "message", for: String.self) { $key in
            if let key {
                MessageWindowView(messageKey: key).environment(model)
            }
        }
        .defaultSize(width: 800, height: 700)

        Settings {
            SettingsView().environment(model)
        }
    }
}

struct MailCommands: Commands {
    let model: MailModel
    @Environment(\.openWindow) private var openWindow

    private var single: String? { model.selection.count == 1 ? model.selection.first : nil }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Message") { openWindow(id: "compose", value: model.newDraft()) }
                .keyboardShortcut("n")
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
