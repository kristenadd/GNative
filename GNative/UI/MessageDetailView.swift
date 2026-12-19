import SwiftUI
import UniformTypeIdentifiers

struct MessageDetailView: View {
    @Environment(MailModel.self) private var model
    let messageKey: String?

    var body: some View {
        if let key = messageKey {
            MessageContentView(messageKey: key)
                .id(key)
        } else if model.selection.count > 1 {
            ContentUnavailableView("\(model.selection.count) messages selected", systemImage: "envelope.stack")
        } else {
            ContentUnavailableView("No Message Selected", systemImage: "envelope")
        }
    }
}

struct MessageContentView: View {
    @Environment(MailModel.self) private var model
    @AppStorage("loadRemoteContent") private var loadRemoteContent = true
    let messageKey: String

    @State private var summary: MessageSummary?
    @State private var body_: MessageBody?
    @State private var error: String?
    @State private var showRemoteOnce = false
    @State private var find = MessageFind()

    var body: some View {
        VStack(spacing: 0) {
            if let summary {
                MessageHeaderView(summary: summary, messageBody: body_)
                Divider()
                if let body_ {
                    MessageInsightsBar(messageKey: messageKey, summary: summary, messageBody: body_)
                }
            }
            if find.isVisible {
                FindBar(find: find)
                Divider()
            }
            ZStack {
                if let body_ {
                    let isPlain = body_.html == nil
                    HTMLView(html: body_.html ?? HTMLView.html(fromPlainText: body_.text ?? ""),
                             allowRemoteContent: loadRemoteContent || showRemoteOnce,
                             isPlainText: isPlain,
                             find: find)
                } else if let error {
                    ContentUnavailableView("Couldn’t Load Message", systemImage: "exclamationmark.triangle", description: Text(error))
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let body_, !loadRemoteContent, !showRemoteOnce, body_.html?.contains("http") == true {
                HStack {
                    Image(systemName: "photo")
                    Text("Remote content in this message has been blocked.")
                    Spacer()
                    Button("Load Remote Content") { showRemoteOnce = true }
                }
                .font(.callout)
                .padding(8)
                .background(.bar)
            }
            if let body_, !body_.visibleAttachments.isEmpty {
                Divider()
                AttachmentStrip(messageKey: messageKey, attachments: body_.visibleAttachments)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .focusedSceneValue(\.messageFind, find)
        .task(id: messageKey) { await load() }
        .onChange(of: model.messages) {
            if let fresh = model.message(messageKey) { summary = fresh }
        }
    }

    private func load() async {
        summary = await model.cachedSummary(messageKey)
        do {
            body_ = try await model.body(for: messageKey)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct MessageHeaderView: View {
    @Environment(MailModel.self) private var model
    let summary: MessageSummary
    let messageBody: MessageBody?
    @State private var showDetails = false

    private var labels: [String] {
        guard let account = model.account(summary.accountID) else { return [] }
        return summary.labelIDs.filter { id in
            !["UNREAD", "STARRED", "IMPORTANT", "SENT", "DRAFT", "CHAT"].contains(id) && !id.hasPrefix("CATEGORY_")
        }
        .map { account.displayName(forLabel: $0) }
        .sorted()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AvatarView(address: summary.from, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(summary.from.display)
                        .font(.system(size: 14, weight: .semibold))
                        .textSelection(.enabled)
                    if !summary.from.name.isEmpty {
                        Text(summary.from.email).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                    Text(MailDateFormat.full(summary.date))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Text(summary.subject.isEmpty ? "(No Subject)" : summary.subject)
                    .font(.system(size: 13, weight: .medium))
                    .textSelection(.enabled)
                recipients("To", summary.to)
                if !summary.cc.isEmpty { recipients("Cc", summary.cc) }
                if showDetails, let replyTo = messageBody?.header("Reply-To") { recipients("Reply-To", replyTo) }
                if !labels.isEmpty || summary.isStarred {
                    HStack(spacing: 4) {
                        if summary.isStarred { Image(systemName: "star.fill").foregroundStyle(.orange).font(.caption) }
                        ForEach(labels, id: \.self) { name in
                            Text(name)
                                .font(.system(size: 10, weight: .medium))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.secondary.opacity(0.15)))
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { showDetails.toggle() }
    }

    private func recipients(_ title: String, _ value: String) -> some View {
        let names = AddressParser.parseList(value).map(\.display).joined(separator: ", ")
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text("\(title):").foregroundStyle(.secondary)
            Text(showDetails ? value : names).lineLimit(showDetails ? nil : 2).textSelection(.enabled)
        }
        .font(.system(size: 12))
    }
}

struct AttachmentStrip: View {
    @Environment(MailModel.self) private var model
    let messageKey: String
    let attachments: [AttachmentInfo]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { a in
                    Button {
                        Task { await model.openAttachment(a, messageKey: messageKey) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(nsImage: NSWorkspace.shared.icon(for: UTType(mimeType: a.mimeType) ?? .data))
                                .resizable().frame(width: 24, height: 24)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(a.filename).font(.system(size: 11, weight: .medium)).lineLimit(1)
                                Text(formatBytes(a.size)).font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Open") { Task { await model.openAttachment(a, messageKey: messageKey) } }
                        Button("Save to Downloads") {
                            let url = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent(a.filename)
                            Task {
                                await model.saveAttachment(a, messageKey: messageKey, to: url)
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        }
                        Button("Save As…") { saveAs(a) }
                    }
                    .help("\(a.filename) — \(formatBytes(a.size))")
                }
            }
            .padding(10)
        }
        .frame(height: 54)
    }

    private func saveAs(_ a: AttachmentInfo) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = a.filename
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.saveAttachment(a, messageKey: messageKey, to: url) }
    }
}

/// Standalone window for a message (double-click in the list).
struct MessageWindowView: View {
    @Environment(MailModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let messageKey: String

    var body: some View {
        MessageContentView(messageKey: messageKey)
            .frame(minWidth: 520, minHeight: 420)
            .toolbar {
                ToolbarItemGroup {
                    Button { model.trash([messageKey]) } label: { Label("Delete", systemImage: "trash") }
                    Button { model.archive([messageKey]) } label: { Label("Archive", systemImage: "archivebox") }
                }
                ToolbarItemGroup {
                    Button { Task { if let id = await model.replyDraft(to: messageKey, all: false) { openWindow(id: "compose", value: id) } } } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
                    Button { Task { if let id = await model.replyDraft(to: messageKey, all: true) { openWindow(id: "compose", value: id) } } } label: { Label("Reply All", systemImage: "arrowshape.turn.up.left.2") }
                    Button { Task { if let id = await model.forwardDraft(of: messageKey) { openWindow(id: "compose", value: id) } } } label: { Label("Forward", systemImage: "arrowshape.turn.up.right") }
                }
            }
    }
}
