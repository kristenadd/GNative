import AppKit
import SwiftUI

/// Persisted expansion state for disclosure rows.
@MainActor @Observable
final class SidebarExpansion {
    private(set) var expanded: Set<String>
    private static let key = "sidebar.expanded"

    init() {
        if let saved = UserDefaults.standard.stringArray(forKey: Self.key) {
            expanded = Set(saved)
        } else {
            expanded = []
        }
    }

    func isExpanded(_ id: String, default def: Bool = false) -> Bool {
        if expanded.contains(id) { return true }
        if expanded.contains("!" + id) { return false }
        return def
    }

    func set(_ id: String, _ value: Bool) {
        expanded.remove(id)
        expanded.remove("!" + id)
        expanded.insert(value ? id : "!" + id)
        UserDefaults.standard.set(Array(expanded), forKey: Self.key)
    }

    func binding(_ id: String, default def: Bool = false) -> Binding<Bool> {
        Binding(get: { self.isExpanded(id, default: def) }, set: { self.set(id, $0) })
    }
}

struct SidebarView: View {
    @Environment(MailModel.self) private var model
    @State private var expansion = SidebarExpansion()
    @State private var newMailbox: NewMailboxRequest?
    @State private var renaming: RenameRequest?
    @State private var deleting: RenameRequest?

    private var selection: Binding<String?> {
        Binding(
            get: { model.selectedMailbox?.stringValue },
            set: { value in
                guard let value, !value.contains("#path:") else { return }
                let parts = value.split(separator: "#", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { return }
                model.selectedMailbox = MailboxRef(accountID: parts[0] == "*" ? nil : parts[0], labelID: parts[1])
            }
        )
    }

    var body: some View {
        List(selection: selection) {
            if model.accounts.count > 1 {
                Section("Mailboxes") {
                    ForEach(["INBOX", "STARRED", "DRAFT", "SENT"], id: \.self) { label in
                        unifiedRow(label)
                    }
                }
            }
            ForEach(model.accounts) { account in
                Section(isExpanded: expansion.binding("section:\(account.id)", default: true)) {
                    ForEach(account.systemTree) { node in
                        MailboxTreeRow(node: node, account: account, expansion: expansion, actions: actions)
                    }
                    if !account.userTree.isEmpty {
                        ForEach(account.userTree) { node in
                            MailboxTreeRow(node: node, account: account, expansion: expansion, actions: actions)
                        }
                    }
                } header: {
                    AccountHeader(account: account, actions: actions)
                }
            }
        }
        .listStyle(.sidebar)
        .frame(minWidth: 200)
        .sheet(item: $newMailbox) { req in
            NewMailboxSheet(request: req)
        }
        .sheet(item: $renaming) { req in
            RenameMailboxSheet(request: req)
        }
        .confirmationDialog("Delete mailbox?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { req in
            Button("Delete “\(req.node.name)”", role: .destructive) {
                Task { await model.deleteMailbox(account: req.account, node: req.node) }
            }
        } message: { req in
            Text("The label “\(req.node.path)” and any labels nested inside it will be deleted from Gmail. Messages are not deleted.")
        }
        .safeAreaInset(edge: .bottom) {
            SidebarFooter()
        }
    }

    private var actions: SidebarActions {
        SidebarActions(
            newMailbox: { account, parent in newMailbox = NewMailboxRequest(account: account, parentPath: parent) },
            rename: { account, node in renaming = RenameRequest(account: account, node: node) },
            delete: { account, node in deleting = RenameRequest(account: account, node: node) }
        )
    }

    @ViewBuilder
    private func unifiedRow(_ label: String) -> some View {
        let name = MailboxTreeBuilder.displayName(forLabelID: label) ?? label
        let unread = label == "INBOX" ? model.accounts.map(\.unreadInbox).reduce(0, +) : 0
        let isInbox = label == "INBOX"
        let title = isInbox ? "All Inboxes" : "All \(name)"
        if isInbox {
            DisclosureGroup(isExpanded: expansion.binding("unified:INBOX")) {
                ForEach(model.accounts) { account in
                    MailboxLabel(title: account.email, systemImage: "tray", unread: account.unreadInbox)
                        .tag("\(account.id)#INBOX")
                        .listRowBackground(SidebarRowHighlight(selected: isSelected("\(account.id)#INBOX")))
                }
            } label: {
                MailboxLabel(title: title, systemImage: "tray.2", unread: unread)
            }
            .tag("*#\(label)")
            .listRowBackground(SidebarRowHighlight(selected: isSelected("*#\(label)")))
        } else {
            MailboxLabel(title: title, systemImage: MailboxTreeBuilder.icon(forLabelID: label), unread: 0)
                .tag("*#\(label)")
                .listRowBackground(SidebarRowHighlight(selected: isSelected("*#\(label)")))
        }
    }

    private func isSelected(_ tag: String) -> Bool { model.selectedMailbox?.stringValue == tag }
}

struct SidebarActions {
    var newMailbox: (Account, String?) -> Void
    var rename: (Account, MailboxNode) -> Void
    var delete: (Account, MailboxNode) -> Void
}

struct AccountHeader: View {
    @Environment(MailModel.self) private var model
    let account: Account
    let actions: SidebarActions

    var body: some View {
        HStack(spacing: 4) {
            Text(account.email)
            if account.isSyncing {
                ProgressView().controlSize(.mini)
            } else if account.needsReauth || account.lastError != nil {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                    .help(account.lastError ?? "")
            }
        }
        .contextMenu {
            Button("New Mailbox…") { actions.newMailbox(account, nil) }
            if account.needsReauth {
                Button("Sign In Again…") { Task { await model.reauthenticate(account) } }
            }
            Button("Get Mail") { Task { await model.syncIncremental(email: account.id) } }
        }
        .dropDestination(for: MailboxDragPayload.self) { items, _ in
            guard let item = items.first, item.accountID == account.id else { return false }
            Task { await model.moveMailbox(account: account, path: item.path, under: nil) }
            return true
        }
    }
}

struct MailboxLabel: View {
    let title: String
    let systemImage: String
    var unread: Int = 0
    var count: Int? = nil
    var tint: Color? = nil
    var highlight: SidebarRowHighlight.Style = .none

    private var isDropTarget: Bool { highlight == .dropTarget }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .foregroundStyle(isDropTarget ? .white : (tint ?? .accentColor))
                .frame(width: 18)
            Text(title).lineLimit(1)
                .foregroundStyle(isDropTarget ? .white : .primary)
            Spacer(minLength: 4)
            if unread > 0 {
                Text("\(unread)")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(isDropTarget ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
            } else if let count, count > 0 {
                Text("\(count)").font(.caption).monospacedDigit()
                    .foregroundStyle(isDropTarget ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.tertiary))
            }
        }
        .padding(.vertical, 1)
        .contentShape(Rectangle())
        .background(SidebarSelectionStyleFixer())
    }
}

/// The sidebar draws its own row highlights: light gray for the selected mailbox and the
/// accent color for the mailbox a drag is over. The system highlight is turned off by
/// `SidebarSelectionStyleFixer`.
struct SidebarRowHighlight: View {
    enum Style { case none, selected, dropTarget }
    let style: Style

    init(_ style: Style) { self.style = style }

    init(selected: Bool, dropTarget: Bool = false) {
        style = dropTarget ? .dropTarget : (selected ? .selected : .none)
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(fill)
            .padding(.horizontal, 10)
    }

    private var fill: Color {
        switch style {
        case .none: .clear
        case .selected: Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
        case .dropTarget: Color(nsColor: .selectedContentBackgroundColor)
        }
    }
}

/// Turns off the outline view's own selection highlight (blue with white text when the
/// sidebar is focused) so `SidebarRowHighlight` is the only one drawn.
struct SidebarSelectionStyleFixer: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { FixerView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class FixerView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            var view = superview
            while let current = view {
                if let table = current as? NSTableView {
                    if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
                    return
                }
                view = current.superview
            }
        }
    }
}

/// One mailbox and (recursively) its nested folders. Accepts dropped messages and folders.
struct MailboxTreeRow: View {
    @Environment(MailModel.self) private var model
    let node: MailboxNode
    let account: Account
    let expansion: SidebarExpansion
    let actions: SidebarActions
    @State private var isTargeted = false

    private var isSelected: Bool { model.selectedMailbox?.stringValue == node.id }

    var body: some View {
        if node.children.isEmpty {
            row
        } else {
            DisclosureGroup(isExpanded: expansion.binding(node.id, default: node.labelID == "INBOX")) {
                ForEach(node.children) { child in
                    AnyView(MailboxTreeRow(node: child, account: account, expansion: expansion, actions: actions))
                }
            } label: {
                row
            }
            .tag(node.id)
            .listRowBackground(SidebarRowHighlight(selected: isSelected, dropTarget: isTargeted))
        }
    }

    private var label: some View {
        MailboxLabel(
            title: node.name,
            systemImage: node.isSystem ? node.systemImage : (node.isSelectable ? "folder" : "folder.badge.questionmark"),
            unread: node.showsTotal ? 0 : (node.labelID == "SENT" || node.labelID == MailboxID.allMail || node.labelID == "TRASH" ? 0 : node.unread),
            count: node.showsTotal ? node.total : nil,
            tint: node.isSystem ? nil : (Color(hex: node.color) ?? .accentColor),
            highlight: SidebarRowHighlight(selected: isSelected, dropTarget: isTargeted).style
        )
    }

    private var row: some View {
        Group {
            if node.isSystem {
                label
            } else {
                label.draggable(MailboxDragPayload(accountID: account.id, path: node.path)) {
                    Label(node.name, systemImage: "folder").padding(6)
                }
            }
        }
        .tag(node.id)
        .listRowBackground(SidebarRowHighlight(selected: isSelected, dropTarget: isTargeted))
        .dropDestination(for: MessageDragPayload.self) { items, _ in
            guard let ref = node.ref else { return false }
            let copy = NSEvent.modifierFlags.contains(.option)
            var handled = false
            for item in items {
                handled = model.move(item.keys, from: item.source, to: ref, copy: copy) || handled
            }
            return handled
        } isTargeted: { targeted in
            let allowed = node.ref.map { MoveRules.canDrop(into: $0.labelID) } ?? false
            isTargeted = targeted && allowed
        }
        .dropDestination(for: MailboxDragPayload.self) { items, _ in
            guard let item = items.first, item.accountID == account.id, canNest else { return false }
            Task { await model.moveMailbox(account: account, path: item.path, under: nestPath) }
            return true
        } isTargeted: { targeted in
            isTargeted = targeted && canNest
        }
        .contextMenu { menu }
    }

    /// Folders can be nested under user folders and under system mailboxes like Inbox.
    private var canNest: Bool {
        guard let id = node.labelID else { return true }
        if !node.isSystem { return true }
        return ["INBOX", "SENT", "DRAFT", "STARRED"].contains(id)
    }

    private var nestPath: String {
        node.isSystem ? (node.labelID ?? node.path) : node.path
    }

    @ViewBuilder
    private var menu: some View {
        if let ref = node.ref {
            Button("Mark All as Read") { Task { await model.markAllRead(in: ref) } }
            Divider()
        }
        if canNest {
            Button("New Mailbox Inside “\(node.name)”…") { actions.newMailbox(account, nestPath) }
        }
        Button("New Mailbox…") { actions.newMailbox(account, nil) }
        if !node.isSystem {
            Divider()
            Button("Rename Mailbox…") { actions.rename(account, node) }
            Button("Delete Mailbox…", role: .destructive) { actions.delete(account, node) }
        }
    }
}

struct SidebarFooter: View {
    @Environment(MailModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            switch model.push.state {
            case .listening:
                Image(systemName: "bolt.fill").foregroundStyle(.green)
                Text("Push connected")
            case .connecting:
                ProgressView().controlSize(.mini)
                Text("Connecting push…")
            case .failed(let msg):
                Image(systemName: "bolt.slash").foregroundStyle(.orange)
                Text("Push unavailable").help(msg)
            case .off:
                if model.activeSyncs > 0 {
                    ProgressView().controlSize(.mini)
                    Text("Checking for mail…")
                } else if let last = model.accounts.compactMap(\.lastSync).max() {
                    Text("Updated \(last.formatted(.relative(presentation: .named)))")
                }
            }
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }
}

// MARK: - Sheets

struct NewMailboxRequest: Identifiable {
    let id = UUID()
    let account: Account
    let parentPath: String?
}

struct RenameRequest: Identifiable {
    let id = UUID()
    let account: Account
    let node: MailboxNode
}

struct NewMailboxSheet: View {
    @Environment(MailModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: NewMailboxRequest
    @State private var name = ""
    @State private var parent: String = ""

    private var parentChoices: [(path: String, title: String)] {
        var out: [(String, String)] = [("", "Top level (\(request.account.email))")]
        for node in request.account.systemTree where ["INBOX", "STARRED", "SENT", "DRAFT"].contains(node.labelID ?? "") {
            out.append((node.labelID ?? node.path, node.name))
            for child in node.children.flatMap({ $0.allNodes() }) {
                let rest = child.path.split(separator: "/").dropFirst().joined(separator: "/")
                out.append((child.path, "\(node.name)/\(rest)"))
            }
        }
        for node in request.account.userTree.flatMap({ $0.allNodes() }) {
            out.append((node.path, node.path))
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Mailbox").font(.headline)
            Form {
                Picker("Location:", selection: $parent) {
                    ForEach(parentChoices, id: \.path) { Text($0.title).tag($0.path) }
                }
                TextField("Name:", text: $name)
            }
            Text("Gmail stores this as the label “\(MailboxTreeBuilder.labelName(parentPath: parent.isEmpty ? nil : parent, name: name.isEmpty ? "Name" : name))”.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("OK") {
                    let account = request.account
                    let parentPath = parent.isEmpty ? nil : parent
                    let n = name
                    Task { await model.createMailbox(account: account, parentPath: parentPath, name: n) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || name.contains("/"))
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { parent = request.parentPath ?? "" }
    }
}

struct RenameMailboxSheet: View {
    @Environment(MailModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: RenameRequest
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Rename “\(request.node.name)”").font(.headline)
            TextField("Name", text: $name)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename") {
                    let n = name
                    Task { await model.renameMailbox(account: request.account, node: request.node, to: n) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.isEmpty || name.contains("/"))
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { name = request.node.name }
    }
}
