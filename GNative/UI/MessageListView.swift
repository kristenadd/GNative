import SwiftUI

struct MessageListView: View {
    @Environment(MailModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @AppStorage("listPreviewLines") private var previewLines = 2

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            ForEach(model.messages) { message in
                MessageRow(message: message, previewLines: previewLines, showAccount: model.selectedMailbox?.isUnified == true && model.accounts.count > 1)
                    .tag(message.id)
                    .draggable(dragPayload(for: message)) {
                        DragPreview(count: dragCount(for: message), subject: message.subject)
                    }
                    .swipeActions(edge: .leading) {
                        Button { model.toggleRead([message.id]) } label: {
                            Label(message.isUnread ? "Read" : "Unread", systemImage: message.isUnread ? "envelope.open" : "envelope.badge")
                        }
                        .tint(.blue)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { model.trash([message.id]) } label: { Label("Trash", systemImage: "trash") }
                        Button { model.archive([message.id]) } label: { Label("Archive", systemImage: "archivebox") }
                            .tint(.purple)
                    }
                    .onAppear {
                        if message.id == model.messages.last?.id { Task { await model.loadMore() } }
                    }
            }
            if model.isLoadingMore {
                HStack { Spacer(); ProgressView().controlSize(.small); Spacer() }
            }
        }
        .listStyle(.inset)
        .alternatingRowBackgrounds(.disabled)
        // Delete / Forward Delete archive the selection (⌘⌫ still moves it to Trash).
        .onDeleteCommand { model.archive() }
        .contextMenu(forSelectionType: String.self) { keys in
            MessageContextMenu(keys: Array(keys))
        } primaryAction: { keys in
            for key in keys { openWindow(id: "message", value: key) }
        }
        .overlay {
            if model.messages.isEmpty {
                if model.isSearching {
                    if model.searchInFlight {
                        ProgressView("Searching Gmail…")
                    } else {
                        ContentUnavailableView.search(text: model.searchText)
                    }
                } else if model.activeSyncs > 0 {
                    ProgressView()
                } else {
                    ContentUnavailableView("No Messages", systemImage: "tray")
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if model.isSearching {
                SearchScopeBar()
            }
        }
        .navigationTitle(model.title)
        .navigationSubtitle(model.subtitle)
        .frame(minWidth: 300)
    }

    /// Dragging a selected row drags the whole selection, like Mail.
    private func dragPayload(for message: MessageSummary) -> MessageDragPayload {
        let keys = model.selection.contains(message.id) ? Array(model.selection) : [message.id]
        let source = model.isSearching ? nil : model.selectedMailbox
        return MessageDragPayload(keys: keys, source: source.map { s in
            s.isUnified ? MailboxRef(accountID: message.accountID, labelID: s.labelID) : s
        })
    }

    private func dragCount(for message: MessageSummary) -> Int {
        model.selection.contains(message.id) ? model.selection.count : 1
    }
}

struct DragPreview: View {
    let count: Int
    let subject: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: count > 1 ? "envelope.stack.fill" : "envelope.fill")
                .foregroundStyle(.white)
            Text(count > 1 ? "\(count) messages" : (subject.isEmpty ? "(No Subject)" : subject))
                .lineLimit(1)
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.accentColor))
    }
}

struct SearchScopeBar: View {
    @Environment(MailModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HStack {
            Picker("Search", selection: $model.searchScope) {
                ForEach(SearchScope.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer()
            if model.searchInFlight { ProgressView().controlSize(.small) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .onChange(of: model.searchScope) { model.submitSearch() }
    }
}

struct MessageRow: View {
    let message: MessageSummary
    var previewLines: Int
    var showAccount: Bool

    private var senderText: String {
        let name = message.from.display
        return name.isEmpty ? "(Unknown sender)" : name
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(spacing: 6) {
                Circle()
                    .fill(message.isUnread ? Color.accentColor : .clear)
                    .frame(width: 9, height: 9)
                if message.isStarred {
                    Image(systemName: "star.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.orange)
                }
            }
            .frame(width: 12)
            .padding(.top, 4)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(senderText)
                        .font(.system(size: 13, weight: message.isUnread ? .bold : .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if message.hasAttachment {
                        Image(systemName: "paperclip").font(.caption).foregroundStyle(.secondary)
                    }
                    Text(MailDateFormat.list(message.date))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Text(message.subject.isEmpty ? "(No Subject)" : message.subject)
                    .font(.system(size: 12, weight: message.isUnread ? .medium : .regular))
                    .lineLimit(1)
                if previewLines > 0 {
                    Text(message.snippet)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(previewLines)
                }
                if showAccount {
                    Text(message.accountID).font(.system(size: 10)).foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

struct MessageContextMenu: View {
    @Environment(MailModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    let keys: [String]

    var body: some View {
        if keys.count == 1, let key = keys.first {
            Button("Open in New Window") { openWindow(id: "message", value: key) }
            Divider()
            Button("Reply") { Task { if let id = await model.replyDraft(to: key, all: false) { openWindow(id: "compose", value: id) } } }
            Button("Reply All") { Task { if let id = await model.replyDraft(to: key, all: true) { openWindow(id: "compose", value: id) } } }
            Button("Forward") { Task { if let id = await model.forwardDraft(of: key) { openWindow(id: "compose", value: id) } } }
            Divider()
        }
        Button("Mark as Read/Unread") { model.toggleRead(keys) }
        Button("Star/Unstar") { model.toggleStar(keys) }
        Divider()
        MoveToMenu(keys: keys, title: "Move to")
        MoveToMenu(keys: keys, title: "Copy to", copy: true)
        Divider()
        Button("Archive") { model.archive(keys) }
        Button(model.selectedMailbox?.labelID == "SPAM" ? "Not Junk" : "Move to Junk") { model.junk(keys) }
        Button("Move to Trash", role: .destructive) { model.trash(keys) }
        if keys.count == 1, let key = keys.first, let message = model.message(key) {
            Divider()
            Button("Create Filter from Message…") {
                FilterPrefill.shared.request = FilterPrefill.Request(accountID: message.accountID, from: message.from.email, subject: nil)
                openSettings()
            }
        }
    }
}

/// Menu of every mailbox in the messages' account.
struct MoveToMenu: View {
    @Environment(MailModel.self) private var model
    let keys: [String]
    let title: String
    var copy = false

    var body: some View {
        let accountIDs = Set(keys.compactMap { MessageKey.split($0)?.account })
        if accountIDs.count == 1, let account = model.account(accountIDs.first) {
            Menu(title) {
                ForEach(account.allMailboxes.filter { MoveRules.canDrop(into: $0.labelID ?? "") }) { node in
                    Button {
                        guard let ref = node.ref else { return }
                        let source = model.selectedMailbox.map { s in s.isUnified ? MailboxRef(accountID: account.id, labelID: s.labelID) : s }
                        model.move(keys, from: model.isSearching ? nil : source, to: ref, copy: copy)
                    } label: {
                        Text(String(repeating: "    ", count: max(0, node.path.split(separator: "/").count - 1)) + node.name)
                    }
                }
            }
        }
    }
}

/// Lets the message list ask the Settings window to open the filter editor prefilled.
@MainActor @Observable
final class FilterPrefill {
    static let shared = FilterPrefill()
    struct Request: Equatable {
        var accountID: String
        var from: String?
        var subject: String?
    }
    var request: Request?
}
