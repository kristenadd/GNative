import SwiftUI
import UniformTypeIdentifiers

struct ComposeView: View {
    @Environment(MailModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let draftID: UUID

    @State private var draft: ComposeDraft?
    @State private var sending = false
    @State private var saving = false
    @State private var error: String?
    @State private var showQuote = false
    @State private var importing = false
    @State private var confirmDiscard = false
    @State private var pendingImages: PendingImageDrop?
    @State private var editor = ComposeEditorController()
    @FocusState private var focus: Field?

    enum Field { case to, cc, bcc, subject, body }

    var body: some View {
        Group {
            if let binding = Binding($draft) {
                form(binding)
            } else {
                ContentUnavailableView("Draft not found", systemImage: "doc")
            }
        }
        .frame(minWidth: 560, minHeight: 440)
        .onAppear {
            draft = model.drafts[draftID]
            // A window macOS restored from a previous run has no draft behind it.
            if draft == nil { dismiss(); return }
            if draft?.to.isEmpty ?? true {
                focus = .to
            } else {
                DispatchQueue.main.async { editor.focus() }
            }
        }
        .onChange(of: draft) { if let draft { model.drafts[draftID] = draft } }
        .navigationTitle(title)
        .alert("Couldn’t Send", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { attach(urls) }
        }
        .sheet(item: $pendingImages) { drop in
            ImageDropSheet(drop: drop) { images in
                pendingImages = nil
                editor.insert(images, at: drop.index)
            } onAttach: { files in
                pendingImages = nil
                draft?.attachments += files
            } onCancel: {
                pendingImages = nil
            }
        }
    }

    private var title: String {
        guard let d = draft else { return "New Message" }
        return d.subject.isEmpty ? "New Message" : d.subject
    }

    @ViewBuilder
    private func form(_ d: Binding<ComposeDraft>) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                AddressField(title: "To:", text: d.to, accountID: d.wrappedValue.accountID)
                    .focused($focus, equals: .to)
                if d.wrappedValue.showCcBcc {
                    Divider()
                    AddressField(title: "Cc:", text: d.cc, accountID: d.wrappedValue.accountID)
                        .focused($focus, equals: .cc)
                    Divider()
                    AddressField(title: "Bcc:", text: d.bcc, accountID: d.wrappedValue.accountID)
                        .focused($focus, equals: .bcc)
                }
                Divider()
                headerRow("Subject:") {
                    TextField("", text: d.subject).textFieldStyle(.plain).focused($focus, equals: .subject)
                }
                Divider()
                headerRow("From:") {
                    Picker("", selection: fromBinding(d)) {
                        ForEach(model.accounts) { account in
                            Section(account.email) {
                                let identities = account.sendAs.isEmpty
                                    ? [GSendAs(sendAsEmail: account.id)]
                                    : account.sendAs.filter { $0.verificationStatus == nil || $0.verificationStatus == "accepted" }
                                ForEach(identities) { s in
                                    Text(s.displayName.map { "\($0) <\(s.sendAsEmail)>" } ?? s.sendAsEmail)
                                        .tag("\(account.id)\n\(s.sendAsEmail)")
                                }
                            }
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                    if !d.wrappedValue.showCcBcc {
                        Button("Cc/Bcc") { d.wrappedValue.showCcBcc = true }.buttonStyle(.link)
                    }
                }
            }
            .padding(.horizontal, 4)

            Divider()

            ComposeBodyEditor(text: d.body, images: d.inlineImages, controller: editor) { urls, index in
                handleDrop(urls, at: index)
            }
            .frame(maxHeight: .infinity)

            if let sig = signature(d.wrappedValue), !sig.isEmpty {
                Text(HTMLEntities.plainText(fromHTML: sig))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 15)
                    .padding(.bottom, 6)
            }

            if d.wrappedValue.quotedText != nil {
                DisclosureGroup(isExpanded: $showQuote) {
                    ScrollView {
                        Text(d.wrappedValue.quotedText ?? "")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 160)
                } label: {
                    Text(d.wrappedValue.kind == .forward ? "Forwarded message" : "Quoted text").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
                .contextMenu {
                    Button("Remove Quoted Text") {
                        d.wrappedValue.quotedText = nil
                        d.wrappedValue.quotedHTML = nil
                    }
                }
            }

            if !d.wrappedValue.attachments.isEmpty || !d.wrappedValue.forwardedAttachments.isEmpty {
                Divider()
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(d.wrappedValue.attachments) { a in
                            chip(a.filename, size: a.data.count) { d.wrappedValue.attachments.removeAll { $0.id == a.id } }
                        }
                        ForEach(d.wrappedValue.forwardedAttachments, id: \.info.id) { a in
                            chip(a.info.filename, size: a.info.size) { d.wrappedValue.forwardedAttachments.removeAll { $0.info.id == a.info.id } }
                        }
                    }
                    .padding(8)
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .dropDestination(for: URL.self) { urls, _ in
            handleDrop(urls, at: nil)
            return true
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    Task { await send() }
                } label: {
                    Label("Send", systemImage: "paperplane.fill")
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(sending || (d.wrappedValue.to + d.wrappedValue.cc + d.wrappedValue.bcc).trimmingCharacters(in: .whitespaces).isEmpty)
                .help("Send (⇧⌘D)")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if sending || saving { ProgressView().controlSize(.small) }
                Button { importing = true } label: { Label("Attach", systemImage: "paperclip") }
                    .help("Attach files")
                Button {
                    Task { await saveDraft() }
                } label: { Label("Save Draft", systemImage: "square.and.arrow.down") }
                    .keyboardShortcut("s", modifiers: .command)
                    .help("Save as Gmail draft (⌘S)")
                Button(role: .destructive) {
                    model.drafts[draftID] = nil
                    dismiss()
                } label: { Label("Discard", systemImage: "trash") }
                    .help("Discard draft")
            }
        }
    }

    private func headerRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(.secondary).frame(width: 60, alignment: .trailing)
            content()
        }
        .font(.system(size: 13))
        .padding(.vertical, 7)
        .padding(.horizontal, 8)
    }

    private func chip(_ name: String, size: Int, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "doc")
            Text(name).lineLimit(1)
            Text(formatBytes(size)).foregroundStyle(.secondary)
            Button(action: remove) { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(Color.secondary.opacity(0.12)))
    }

    private func fromBinding(_ d: Binding<ComposeDraft>) -> Binding<String> {
        Binding(
            get: { "\(d.wrappedValue.accountID)\n\(d.wrappedValue.fromEmail)" },
            set: { value in
                let parts = value.split(separator: "\n").map(String.init)
                guard parts.count == 2 else { return }
                d.wrappedValue.accountID = parts[0]
                d.wrappedValue.fromEmail = parts[1]
            }
        )
    }

    private func signature(_ d: ComposeDraft) -> String? {
        let account = model.account(d.accountID)
        return account?.sendAs.first { $0.sendAsEmail.lowercased() == d.fromEmail.lowercased() }?.signature
    }

    /// Images ask whether to embed or attach; other files are attached.
    private func handleDrop(_ urls: [URL], at index: Int?) {
        let images = urls.filter(ImageResizer.isImage)
        attach(urls.filter { !ImageResizer.isImage($0) })
        let items = images.compactMap { url -> PendingImageDrop.Item? in
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return nil }
            return PendingImageDrop.Item(filename: url.lastPathComponent, data: data, thumbnail: NSImage(data: data))
        }
        if !items.isEmpty { pendingImages = PendingImageDrop(items: items, index: index) }
    }

    private func attach(_ urls: [URL]) {
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { continue }
            draft?.attachments.append(OutgoingAttachment(filename: url.lastPathComponent,
                                                         mimeType: OutgoingAttachment.mimeType(forFilename: url.lastPathComponent),
                                                         data: data))
        }
    }

    private func send() async {
        guard let d = draft else { return }
        sending = true
        defer { sending = false }
        do {
            try await model.send(d)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func saveDraft() async {
        guard let d = draft else { return }
        saving = true
        defer { saving = false }
        do {
            let id = try await model.saveDraft(d)
            draft?.gmailDraftID = id
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Address field with autocomplete from cached correspondents.
struct AddressField: View {
    @Environment(MailModel.self) private var model
    let title: String
    @Binding var text: String
    let accountID: String
    @State private var suggestions: [EmailAddress] = []

    var body: some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(.secondary).frame(width: 60, alignment: .trailing)
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .onSubmit { if let s = suggestions.first { complete(s) } }
        }
        .font(.system(size: 13))
        .padding(.vertical, 7)
        .padding(.horizontal, 8)
        .popover(isPresented: Binding(get: { !suggestions.isEmpty }, set: { if !$0 { suggestions = [] } }), arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(suggestions, id: \.email) { s in
                    Button { complete(s) } label: {
                        HStack {
                            AvatarView(address: s, size: 20)
                            Text(s.name.isEmpty ? s.email : "\(s.name)")
                            if !s.name.isEmpty { Text(s.email).foregroundStyle(.secondary) }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                        .padding(.horizontal, 10).padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)
            .frame(minWidth: 320)
        }
        .task(id: text) {
            let token = currentToken
            guard token.count >= 2, !token.contains("@") || !token.contains(".") else { suggestions = []; return }
            try? await Task.sleep(nanoseconds: 120_000_000)
            suggestions = await model.addressSuggestions(prefix: token, accountID: accountID)
        }
    }

    private var currentToken: String {
        let last = text.split(separator: ",", omittingEmptySubsequences: false).last ?? ""
        return last.trimmingCharacters(in: .whitespaces)
    }

    private func complete(_ s: EmailAddress) {
        var parts = text.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        if !parts.isEmpty { parts.removeLast() }
        parts.append(MIMEBuilder.formatAddress(s))
        text = parts.filter { !$0.isEmpty }.joined(separator: ", ") + ", "
        suggestions = []
    }
}
