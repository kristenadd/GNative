import SwiftUI

struct MainWindow: View {
    @Environment(MailModel.self) private var model
    @AppStorage(AppSection.storageKey) private var section: AppSection = .mail

    var body: some View {
        @Bindable var model = model
        Group {
            if model.accounts.isEmpty {
                WelcomeView()
            } else {
                switch section {
                case .mail: MailSection()
                case .calendar: CalendarSection()
                case .contacts: ContactsSection()
                }
            }
        }
        .frame(minWidth: 900, minHeight: 560)
        .alert("Something went wrong", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

/// Mail: mailboxes, message list and message.
struct MailSection: View {
    @Environment(MailModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var columnVisibility = NavigationSplitViewVisibility.all

    private var detailKey: String? {
        model.selection.count == 1 ? model.selection.first : nil
    }

    var body: some View {
        @Bindable var model = model
        Group {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    SidebarView()
                        .navigationSplitViewColumnWidth(min: 180, ideal: 230, max: 360)
                } content: {
                    MessageListView()
                        .navigationSplitViewColumnWidth(min: 280, ideal: 380, max: 600)
                } detail: {
                    MessageDetailView(messageKey: detailKey)
                }
                .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search")
                .onSubmit(of: .search) { model.submitSearch() }
                .onChange(of: model.searchText) { model.searchChanged() }
                .toolbar { toolbar }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                Task { await model.getMail() }
            } label: {
                Label("Get Mail", systemImage: "envelope")
            }
            .help("Get new messages")
            Button {
                openWindow(id: "compose", value: model.newDraft())
            } label: {
                Label("New Message", systemImage: "square.and.pencil")
            }
            .help("Compose a new message")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            ControlGroup {
                Button { model.archive() } label: { Label("Archive", systemImage: "archivebox") }
                    .help("Archive")
                Button { model.trash() } label: { Label("Delete", systemImage: "trash") }
                    .help("Move to Trash")
                Button { model.junk() } label: { Label("Junk", systemImage: "xmark.bin") }
                    .help(model.selectedMailbox?.labelID == "SPAM" ? "Not Junk" : "Move to Junk")
            }
            .disabled(model.selection.isEmpty)

            ControlGroup {
                Button { reply(all: false) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
                    .help("Reply")
                Button { reply(all: true) } label: { Label("Reply All", systemImage: "arrowshape.turn.up.left.2") }
                    .help("Reply All")
                Button { forward() } label: { Label("Forward", systemImage: "arrowshape.turn.up.right") }
                    .help("Forward")
            }
            .disabled(model.selection.count != 1)

            Button { model.toggleStar() } label: { Label("Star", systemImage: "star") }
                .help("Star or unstar")
                .disabled(model.selection.isEmpty)

            Menu {
                MoveToMenuContent(keys: Array(model.selection))
            } label: {
                Label("Move", systemImage: "folder")
            }
            .help("Move to mailbox")
            .disabled(model.selection.isEmpty)
        }
    }

    private func reply(all: Bool) {
        guard let key = model.selection.first else { return }
        Task { if let id = await model.replyDraft(to: key, all: all) { openWindow(id: "compose", value: id) } }
    }

    private func forward() {
        guard let key = model.selection.first else { return }
        Task { if let id = await model.forwardDraft(of: key) { openWindow(id: "compose", value: id) } }
    }
}

/// The items of a "Move to" menu, for the toolbar.
struct MoveToMenuContent: View {
    @Environment(MailModel.self) private var model
    let keys: [String]

    var body: some View {
        let accountIDs = Set(keys.compactMap { MessageKey.split($0)?.account })
        if accountIDs.count == 1, let account = model.account(accountIDs.first) {
            ForEach(account.allMailboxes.filter { MoveRules.canDrop(into: $0.labelID ?? "") }) { node in
                Button(String(repeating: "    ", count: max(0, node.path.split(separator: "/").count - 1)) + node.name) {
                    guard let ref = node.ref else { return }
                    let source = model.selectedMailbox.map { s in s.isUnified ? MailboxRef(accountID: account.id, labelID: s.labelID) : s }
                    model.move(keys, from: model.isSearching ? nil : source, to: ref, copy: false)
                }
            }
        } else {
            Text("Select messages from one account")
        }
    }
}

struct WelcomeView: View {
    @Environment(MailModel.self) private var model
    @State private var clientID = OAuthConfig.clientID
    @State private var clientSecret = OAuthConfig.clientSecret
    @State private var configured = OAuthConfig.isConfigured

    var body: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)
            Text("Welcome to GNative").font(.largeTitle.weight(.semibold))
            Text("A native Mac mail app for Gmail.").foregroundStyle(.secondary)

            if !configured {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Connect a Google OAuth client").font(.headline)
                        Text("GNative talks to Gmail with your own Google Cloud OAuth client (type **Desktop app**) with the Gmail API enabled. See README.md for the two-minute setup.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        TextField("Client ID", text: $clientID)
                        SecureField("Client secret", text: $clientSecret)
                        HStack {
                            Link("Open Google Cloud Console", destination: URL(string: "https://console.cloud.google.com/apis/credentials")!)
                            Spacer()
                            Button("Save") {
                                OAuthConfig.save(clientID: clientID, clientSecret: clientSecret)
                                configured = OAuthConfig.isConfigured
                            }
                            .disabled(clientID.isEmpty)
                        }
                    }
                    .padding(6)
                }
                .frame(width: 460)
            } else {
                Button {
                    Task { await model.addAccount() }
                } label: {
                    Label("Sign In with Google", systemImage: "person.crop.circle.badge.plus")
                        .padding(.horizontal, 10).padding(.vertical, 4)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .disabled(model.isSigningIn)
                if model.isSigningIn {
                    Text("Finish signing in in your browser…").font(.callout).foregroundStyle(.secondary)
                }
                Button("Change OAuth Client…") { configured = false }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
