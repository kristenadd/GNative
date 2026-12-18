import SwiftUI

struct SettingsView: View {
    @Environment(MailModel.self) private var model
    @State private var tab = "accounts"
    @State private var prefill = FilterPrefill.shared

    var body: some View {
        TabView(selection: $tab) {
            AccountsSettings()
                .tabItem { Label("Accounts", systemImage: "at") }.tag("accounts")
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }.tag("general")
            FiltersSettings()
                .tabItem { Label("Filters", systemImage: "line.3.horizontal.decrease.circle") }.tag("filters")
            LabelsSettings()
                .tabItem { Label("Labels", systemImage: "folder") }.tag("labels")
            VacationSettings()
                .tabItem { Label("Vacation", systemImage: "airplane") }.tag("vacation")
            SignatureSettings()
                .tabItem { Label("Signatures", systemImage: "signature") }.tag("signatures")
            ForwardingSettings()
                .tabItem { Label("Forwarding & IMAP", systemImage: "arrow.triangle.branch") }.tag("forwarding")
            PushSettings()
                .tabItem { Label("Push", systemImage: "bolt") }.tag("push")
        }
        .frame(width: 720, height: 520)
        .onAppear { if prefill.request != nil { tab = "filters" } }
        .onChange(of: prefill.request) { if prefill.request != nil { tab = "filters" } }
    }
}

/// Picks which account a per-account settings pane edits.
struct AccountPicker: View {
    @Environment(MailModel.self) private var model
    @Binding var accountID: String

    var body: some View {
        HStack {
            if model.accounts.count > 1 {
                Picker("Account:", selection: $accountID) {
                    ForEach(model.accounts) { Text($0.email).tag($0.id) }
                }
                .fixedSize()
            } else if let a = model.accounts.first {
                Text(a.email).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .onAppear {
            if model.account(accountID) == nil { accountID = model.accounts.first?.id ?? "" }
        }
    }
}

/// Shared container for per-account panes: account picker, loading and error states.
struct AccountPane<Content: View>: View {
    @Environment(MailModel.self) private var model
    @Binding var accountID: String
    var loading: Bool
    var error: String?
    @ViewBuilder var content: (Account) -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AccountPicker(accountID: $accountID)
            if let account = model.account(accountID) {
                if loading {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    content(account)
                }
            } else {
                ContentUnavailableView("No Accounts", systemImage: "person.crop.circle.badge.questionmark",
                                       description: Text("Add a Gmail account in the Accounts tab."))
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .lineLimit(3)
            }
        }
        .padding(20)
    }
}

// MARK: - Accounts

struct AccountsSettings: View {
    @Environment(MailModel.self) private var model
    @State private var selection: String?
    @State private var confirmRemove: Account?
    @State private var clientID = OAuthConfig.clientID
    @State private var clientSecret = OAuthConfig.clientSecret

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 0) {
                    List(selection: $selection) {
                        ForEach(model.accounts) { account in
                            HStack {
                                AvatarView(address: EmailAddress(name: account.displayName, email: account.email), size: 28)
                                VStack(alignment: .leading) {
                                    Text(account.displayName == account.email ? "Gmail" : account.displayName).font(.headline)
                                    Text(account.email).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .tag(account.id)
                        }
                        .onMove { model.moveAccount(from: $0, to: $1) }
                    }
                    .listStyle(.bordered)
                    HStack(spacing: 0) {
                        Button { Task { await model.addAccount() } } label: { Image(systemName: "plus").frame(width: 24, height: 20) }
                            .disabled(!OAuthConfig.isConfigured || model.isSigningIn)
                        Button { confirmRemove = model.account(selection) } label: { Image(systemName: "minus").frame(width: 24, height: 20) }
                            .disabled(selection == nil)
                        Spacer()
                    }
                    .buttonStyle(.borderless)
                    .padding(4)
                }
                .frame(width: 260)

                VStack(alignment: .leading, spacing: 10) {
                    if let account = model.account(selection) {
                        Text(account.email).font(.title3.weight(.semibold))
                        LabeledContent("Status") {
                            if account.needsReauth { Text("Needs sign-in").foregroundStyle(.orange) }
                            else if let e = account.lastError { Text(e).foregroundStyle(.orange).lineLimit(3) }
                            else if let d = account.lastSync { Text("Synced \(d.formatted(.relative(presentation: .named)))") }
                            else { Text("Waiting") }
                        }
                        LabeledContent("Labels", value: "\(account.labels.filter { !$0.isSystem }.count)")
                        LabeledContent("Inbox", value: "\(account.label("INBOX")?.messagesTotal ?? 0) messages")
                        HStack {
                            Button("Sign In Again…") { Task { await model.reauthenticate(account) } }
                            Button("Sync Now") { Task { await model.syncIncremental(email: account.id) } }
                        }
                    } else {
                        Text("Select an account, or click + to add another Gmail account.").foregroundStyle(.secondary)
                    }
                    if model.isSigningIn {
                        Label("Finish signing in in your browser…", systemImage: "safari").foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
            GroupBox("Google OAuth client") {
                Grid(alignment: .leading) {
                    GridRow {
                        Text("Client ID:")
                        TextField("…apps.googleusercontent.com", text: $clientID)
                    }
                    GridRow {
                        Text("Secret:")
                        SecureField("", text: $clientSecret)
                    }
                    GridRow {
                        Color.clear.frame(height: 1)
                        HStack {
                            Text("Desktop-app client from Google Cloud Console. Shared by all accounts.").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Save") { OAuthConfig.save(clientID: clientID, clientSecret: clientSecret) }
                        }
                    }
                }
                .padding(4)
            }
        }
        .padding(20)
        .onAppear { if selection == nil { selection = model.accounts.first?.id } }
        .confirmationDialog("Remove account?", isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }), presenting: confirmRemove) { account in
            Button("Remove \(account.email)", role: .destructive) {
                Task { await model.removeAccount(account) }
            }
        } message: { _ in
            Text("GNative signs out and deletes its local cache for this account. Nothing is deleted from Gmail.")
        }
    }
}

// MARK: - General

struct GeneralSettings: View {
    @Environment(MailModel.self) private var model
    @AppStorage("loadRemoteContent") private var loadRemoteContent = true
    @AppStorage("markReadDelay") private var markReadDelay = 0.0
    @AppStorage("listPreviewLines") private var previewLines = 2
    @AppStorage("pollInterval") private var pollInterval = 60.0
    @AppStorage("notifications") private var notifications = true
    @AppStorage("showImportant") private var showImportant = false
    @State private var language = ""
    @State private var accountID = ""

    var body: some View {
        Form {
            Section("Viewing") {
                Picker("Mark messages as read:", selection: $markReadDelay) {
                    Text("Immediately").tag(0.0)
                    Text("After 2 seconds").tag(2.0)
                    Text("After 5 seconds").tag(5.0)
                    Text("Never").tag(-1.0)
                }
                Picker("List preview:", selection: $previewLines) {
                    Text("None").tag(0)
                    Text("1 line").tag(1)
                    Text("2 lines").tag(2)
                    Text("3 lines").tag(3)
                }
                Toggle("Load remote content in messages", isOn: $loadRemoteContent)
                Toggle("Show Important mailbox", isOn: $showImportant)
                    .onChange(of: showImportant) { model.accounts.forEach { $0.rebuildTree() } }
            }
            Section("Updates") {
                UpdatesRow(updater: .shared)
            }
            Section("Checking for mail") {
                Picker("Check for new messages:", selection: $pollInterval) {
                    Text("Every minute").tag(60.0)
                    Text("Every 5 minutes").tag(300.0)
                    Text("Every 15 minutes").tag(900.0)
                    Text("Every 30 minutes").tag(1800.0)
                }
                Text("With Gmail push enabled (Push tab), new mail arrives within seconds and polling becomes a slow safety net.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Show notifications for new Inbox messages", isOn: $notifications)
            }
            Section("Gmail") {
                AccountPicker(accountID: $accountID)
                LanguageRow(accountID: accountID)
            }
        }
        .formStyle(.grouped)
    }
}

struct UpdatesRow: View {
    @ObservedObject var updater: Updater

    var body: some View {
        Toggle("Automatically check for updates", isOn: $updater.automaticallyChecks)
        HStack {
            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"))")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Check Now") { updater.checkForUpdates() }
                .disabled(!updater.canCheckForUpdates)
        }
    }
}

struct LanguageRow: View {
    @Environment(MailModel.self) private var model
    let accountID: String
    @State private var language = ""
    @State private var original = ""
    @State private var status: String?

    private static let languages: [(String, String)] = [
        ("en", "English (US)"), ("en-GB", "English (UK)"), ("es", "Español"), ("fr", "Français"), ("de", "Deutsch"),
        ("it", "Italiano"), ("pt-BR", "Português (Brasil)"), ("nl", "Nederlands"), ("ja", "日本語"), ("zh-CN", "中文（简体）"), ("ko", "한국어"),
    ]

    var body: some View {
        HStack {
            Picker("Gmail display language:", selection: $language) {
                if !Self.languages.contains(where: { $0.0 == language }) && !language.isEmpty { Text(language).tag(language) }
                ForEach(Self.languages, id: \.0) { Text($0.1).tag($0.0) }
            }
            if language != original {
                Button("Save") {
                    Task {
                        guard let a = model.account(accountID) else { return }
                        do { _ = try await a.api.updateLanguage(GLanguage(displayLanguage: language)); original = language; status = nil }
                        catch { status = error.localizedDescription }
                    }
                }
            }
        }
        .task(id: accountID) {
            guard let a = model.account(accountID) else { return }
            if let l = try? await a.api.language() { language = l.displayLanguage ?? ""; original = language }
        }
        if let status { Text(status).font(.caption).foregroundStyle(.orange) }
    }
}

// MARK: - Push

struct PushSettings: View {
    @Environment(MailModel.self) private var model

    var body: some View {
        @Bindable var push = model.push
        Form {
            Section {
                Text("Gmail push delivers changes within seconds through Google Cloud Pub/Sub. GNative creates the topic, grants Gmail permission to publish, creates a pull subscription, and registers every account with it. Use a Cloud project you own with the Pub/Sub API enabled.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Google Cloud") {
                TextField("Project ID:", text: $push.config.project)
                TextField("Topic:", text: $push.config.topic)
                TextField("Subscription:", text: $push.config.subscription)
                Picker("Cloud project owner:", selection: $push.config.ownerAccount) {
                    Text("Choose…").tag("")
                    ForEach(model.accounts) { Text($0.email).tag($0.id) }
                }
            }
            Section("Status") {
                HStack {
                    switch push.state {
                    case .off: Label("Off — checking by polling", systemImage: "bolt.slash")
                    case .connecting: ProgressView().controlSize(.small); Text("Connecting…")
                    case .listening: Label("Listening for changes", systemImage: "bolt.fill").foregroundStyle(.green)
                    case .failed(let m): Label(m, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).lineLimit(4)
                    }
                    Spacer()
                    if push.config.enabled {
                        Button("Turn Off") { Task { await push.disable() } }
                        Button("Reconnect") { Task { await push.start(setup: true) } }
                    } else {
                        Button("Enable Push") { Task { await push.enable() } }
                            .disabled(!push.config.isComplete)
                    }
                }
                if let last = push.lastNotification {
                    Text("Last notification \(last.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if push.config.ownerAccount.isEmpty { push.config.ownerAccount = model.accounts.first?.id ?? "" }
        }
    }
}
