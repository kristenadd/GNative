import SwiftUI

// MARK: - Labels

struct LabelsSettings: View {
    @Environment(MailModel.self) private var model
    @State private var accountID = ""
    @State private var selection: String?
    @State private var newMailbox: NewMailboxRequest?
    @State private var renaming: RenameRequest?
    @State private var error: String?

    /// Gmail's allowed label background colors (a representative subset).
    static let palette: [(bg: String, fg: String)] = [
        ("#4a86e8", "#ffffff"), ("#16a766", "#ffffff"), ("#ffad47", "#ffffff"), ("#f691b3", "#ffffff"),
        ("#a479e2", "#ffffff"), ("#e66550", "#ffffff"), ("#fad165", "#000000"), ("#43d692", "#ffffff"),
        ("#2da2bb", "#ffffff"), ("#666666", "#ffffff"), ("#cccccc", "#000000"), ("#b99aff", "#ffffff"),
    ]

    var body: some View {
        AccountPane(accountID: $accountID, loading: false, error: error) { account in
            let nodes = account.userTree.flatMap { $0.allNodes() }
                + account.systemTree.flatMap { $0.children.flatMap { $0.allNodes() } }
            let labels = nodes.filter(\.isSelectable).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            VStack(alignment: .leading, spacing: 0) {
                Table(labels, selection: $selection) {
                    TableColumn("Label") { node in
                        HStack(spacing: 6) {
                            Circle().fill(Color(hex: node.color) ?? .secondary.opacity(0.3)).frame(width: 10, height: 10)
                            Text(node.path)
                        }
                    }
                    TableColumn("Messages") { node in Text("\(node.total)").monospacedDigit() }.width(70)
                    TableColumn("Unread") { node in Text("\(node.unread)").monospacedDigit() }.width(60)
                    TableColumn("Show in list") { node in
                        Toggle("", isOn: visibilityBinding(node, account: account)).labelsHidden()
                    }.width(80)
                    TableColumn("Color") { node in
                        Menu {
                            Button("No Color") { Task { await setColor(node, account: account, nil) } }
                            ForEach(Self.palette, id: \.bg) { c in
                                Button { Task { await setColor(node, account: account, c) } } label: {
                                    Label(c.bg, systemImage: "circle.fill")
                                }
                            }
                        } label: { Text("Color") }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }.width(70)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let node = labels.first(where: { ids.contains($0.id) }) {
                        Button("Rename…") { renaming = RenameRequest(account: account, node: node) }
                        Button("New Label Inside…") { newMailbox = NewMailboxRequest(account: account, parentPath: node.path) }
                        Button("Delete", role: .destructive) { Task { await model.deleteMailbox(account: account, node: node) } }
                    }
                }
                HStack(spacing: 0) {
                    Button { newMailbox = NewMailboxRequest(account: account, parentPath: labels.first { $0.id == selection }?.path) } label: {
                        Image(systemName: "plus").frame(width: 24, height: 20)
                    }
                    Button {
                        if let node = labels.first(where: { $0.id == selection }) { Task { await model.deleteMailbox(account: account, node: node) } }
                    } label: { Image(systemName: "minus").frame(width: 24, height: 20) }
                    .disabled(selection == nil)
                    Button("Rename…") {
                        if let node = labels.first(where: { $0.id == selection }) { renaming = RenameRequest(account: account, node: node) }
                    }
                    .disabled(selection == nil)
                    .padding(.leading, 6)
                    Spacer()
                    Text("Use “/” in names to nest: INBOX/Family appears inside Inbox.").font(.caption).foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .padding(.top, 6)
            }
        }
        .sheet(item: $newMailbox) { NewMailboxSheet(request: $0) }
        .sheet(item: $renaming) { RenameMailboxSheet(request: $0) }
    }

    private func visibilityBinding(_ node: MailboxNode, account: Account) -> Binding<Bool> {
        Binding(
            get: { account.label(node.labelID ?? "")?.labelListVisibility != "labelHide" },
            set: { show in
                guard let id = node.labelID else { return }
                Task {
                    do {
                        _ = try await account.api.patchLabel(id: id, .init(labelListVisibility: show ? "labelShow" : "labelHide"))
                        try await account.engine.refreshLabels(force: true)
                    } catch { self.error = error.localizedDescription }
                }
            }
        )
    }

    private func setColor(_ node: MailboxNode, account: Account, _ c: (bg: String, fg: String)?) async {
        guard let id = node.labelID else { return }
        do {
            let color = c.map { GLabel.LabelColor(textColor: $0.fg, backgroundColor: $0.bg) }
            _ = try await account.api.patchLabel(id: id, .init(color: color ?? GLabel.LabelColor(textColor: nil, backgroundColor: nil)))
            try await account.engine.refreshLabels(force: true)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Vacation

struct VacationSettings: View {
    @Environment(MailModel.self) private var model
    @State private var accountID = ""
    @State private var v = GVacation()
    @State private var loading = false
    @State private var saving = false
    @State private var error: String?
    @State private var saved = false
    @State private var hasStart = false
    @State private var hasEnd = false
    @State private var start = Date()
    @State private var end = Date().addingTimeInterval(7 * 86400)
    @State private var bodyText = ""

    var body: some View {
        AccountPane(accountID: $accountID, loading: loading, error: error) { _ in
            Form {
                Toggle("Vacation responder on", isOn: Binding(get: { v.enableAutoReply ?? false }, set: { v.enableAutoReply = $0 }))
                    .font(.headline)
                Section {
                    HStack {
                        Toggle("First day:", isOn: $hasStart)
                        DatePicker("", selection: $start, displayedComponents: .date).labelsHidden().disabled(!hasStart)
                    }
                    HStack {
                        Toggle("Last day:", isOn: $hasEnd)
                        DatePicker("", selection: $end, displayedComponents: .date).labelsHidden().disabled(!hasEnd)
                    }
                    TextField("Subject:", text: Binding(get: { v.responseSubject ?? "" }, set: { v.responseSubject = $0 }))
                    VStack(alignment: .leading) {
                        Text("Message:")
                        TextEditor(text: $bodyText)
                            .font(.body)
                            .frame(minHeight: 120)
                    }
                    Toggle("Only send a response to people in my Contacts", isOn: Binding(get: { v.restrictToContacts ?? false }, set: { v.restrictToContacts = $0 }))
                    Toggle("Only send a response to people in my domain", isOn: Binding(get: { v.restrictToDomain ?? false }, set: { v.restrictToDomain = $0 }))
                }
                .disabled(!(v.enableAutoReply ?? false))
                HStack {
                    if saved { Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                    Spacer()
                    Button("Save Changes") { Task { await save() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(saving)
                }
            }
            .formStyle(.grouped)
        }
        .task(id: accountID) { await load() }
    }

    private func load() async {
        guard let a = model.account(accountID) else { return }
        loading = true
        defer { loading = false }
        do {
            v = try await a.api.vacation()
            bodyText = v.responseBodyPlainText ?? v.responseBodyHtml.map(HTMLEntities.plainText(fromHTML:)) ?? ""
            if let s = v.startTime, let ms = Double(s) { hasStart = true; start = Date(timeIntervalSince1970: ms / 1000) } else { hasStart = false }
            if let e = v.endTime, let ms = Double(e) { hasEnd = true; end = Date(timeIntervalSince1970: ms / 1000) } else { hasEnd = false }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() async {
        guard let a = model.account(accountID) else { return }
        saving = true
        defer { saving = false }
        var out = v
        out.responseBodyPlainText = bodyText
        out.responseBodyHtml = nil
        let cal = Calendar.current
        out.startTime = hasStart ? String(Int64(cal.startOfDay(for: start).timeIntervalSince1970 * 1000)) : nil
        out.endTime = hasEnd ? String(Int64((cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: end)) ?? end).timeIntervalSince1970 * 1000 - 1)) : nil
        do {
            v = try await a.api.updateVacation(out)
            error = nil
            saved = true
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            saved = false
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Signatures

struct SignatureSettings: View {
    @Environment(MailModel.self) private var model
    @State private var accountID = ""
    @State private var identities: [GSendAs] = []
    @State private var selected = ""
    @State private var html = ""
    @State private var displayName = ""
    @State private var editAsHTML = false
    @State private var plain = ""
    @State private var loading = false
    @State private var error: String?
    @State private var saved = false

    var body: some View {
        AccountPane(accountID: $accountID, loading: loading, error: error) { _ in
            HStack(alignment: .top, spacing: 14) {
                List(identities, selection: $selected) { s in
                    VStack(alignment: .leading) {
                        Text(s.displayName?.isEmpty == false ? s.displayName! : s.sendAsEmail).font(.headline)
                        Text(s.sendAsEmail).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(s.sendAsEmail)
                }
                .listStyle(.bordered)
                .frame(width: 220)

                VStack(alignment: .leading, spacing: 8) {
                    TextField("Name shown to recipients:", text: $displayName)
                    HStack {
                        Text("Signature").font(.headline)
                        Spacer()
                        Toggle("Edit HTML", isOn: $editAsHTML).toggleStyle(.switch).controlSize(.small)
                    }
                    if editAsHTML {
                        TextEditor(text: $html).font(.system(.body, design: .monospaced)).frame(minHeight: 110)
                    } else {
                        TextEditor(text: $plain).frame(minHeight: 110)
                    }
                    Text("Preview").font(.caption).foregroundStyle(.secondary)
                    HTMLView(html: editAsHTML ? html : plainToHTML(plain), allowRemoteContent: true)
                        .frame(minHeight: 90)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
                    HStack {
                        if saved { Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                        Spacer()
                        Button("Save Signature") { Task { await save() } }.keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .task(id: accountID) { await load() }
        .onChange(of: selected) { select() }
        .onChange(of: editAsHTML) {
            if editAsHTML { html = plainToHTML(plain) } else { plain = HTMLEntities.plainText(fromHTML: html) }
        }
    }

    private func plainToHTML(_ s: String) -> String {
        HTMLEntities.escape(s).replacingOccurrences(of: "\n", with: "<br>")
    }

    private func load() async {
        guard let a = model.account(accountID) else { return }
        loading = true
        defer { loading = false }
        do {
            identities = try await a.api.sendAs()
            a.sendAs = identities
            if !identities.contains(where: { $0.sendAsEmail == selected }) {
                selected = identities.first { $0.isPrimary == true }?.sendAsEmail ?? identities.first?.sendAsEmail ?? ""
            }
            select()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func select() {
        guard let s = identities.first(where: { $0.sendAsEmail == selected }) else { return }
        html = s.signature ?? ""
        plain = HTMLEntities.plainText(fromHTML: html)
        displayName = s.displayName ?? ""
        // Keep rich signatures in HTML mode so formatting isn't lost.
        editAsHTML = html.range(of: "<(a|img|b|i|span|font|table|strong|em)[\\s>]", options: [.regularExpression, .caseInsensitive]) != nil
    }

    private func save() async {
        guard let a = model.account(accountID), var s = identities.first(where: { $0.sendAsEmail == selected }) else { return }
        s.signature = editAsHTML ? html : plainToHTML(plain)
        s.displayName = displayName
        do {
            let updated = try await a.api.patchSendAs(s)
            if let i = identities.firstIndex(where: { $0.sendAsEmail == updated.sendAsEmail }) { identities[i] = updated }
            a.sendAs = identities
            error = nil
            saved = true
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            saved = false
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Forwarding, POP & IMAP

struct ForwardingSettings: View {
    @Environment(MailModel.self) private var model
    @State private var accountID = ""
    @State private var forwarding = GAutoForwarding()
    @State private var addresses: [GForwardingAddress] = []
    @State private var imap = GImap()
    @State private var pop = GPop()
    @State private var loading = false
    @State private var error: String?
    @State private var saved = false

    var body: some View {
        AccountPane(accountID: $accountID, loading: loading, error: error) { _ in
            Form {
                Section("Forwarding") {
                    LabeledContent("Automatic forwarding") {
                        if forwarding.enabled == true {
                            Text("On — to \(forwarding.emailAddress ?? "") (\(dispositionName(forwarding.disposition)))")
                        } else {
                            Text("Off")
                        }
                    }
                    if !addresses.isEmpty {
                        LabeledContent("Forwarding addresses") {
                            VStack(alignment: .trailing) {
                                ForEach(addresses) { a in
                                    Text("\(a.forwardingEmail) — \(a.verificationStatus ?? "")")
                                }
                            }
                        }
                    }
                    Text("Google only lets domain-administered service accounts change automatic forwarding through the API; use Gmail on the web to change it. Verified addresses above can be used in filters.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("IMAP access") {
                    Toggle("Enable IMAP", isOn: Binding(get: { imap.enabled ?? false }, set: { imap.enabled = $0 }))
                    Toggle("Auto-expunge", isOn: Binding(get: { imap.autoExpunge ?? true }, set: { imap.autoExpunge = $0 }))
                        .disabled(!(imap.enabled ?? false))
                    Picker("When a message is deleted in IMAP:", selection: Binding(get: { imap.expungeBehavior ?? "archive" }, set: { imap.expungeBehavior = $0 })) {
                        Text("Archive it").tag("archive")
                        Text("Move it to Trash").tag("trash")
                        Text("Delete it forever").tag("deleteForever")
                    }
                    .disabled(!(imap.enabled ?? false))
                    Picker("Folder size limit:", selection: Binding(get: { imap.maxFolderSize ?? 0 }, set: { imap.maxFolderSize = $0 })) {
                        Text("No limit").tag(0)
                        ForEach([1000, 2000, 5000, 10000], id: \.self) { Text("\($0) messages").tag($0) }
                    }
                    .disabled(!(imap.enabled ?? false))
                }
                Section("POP download") {
                    Picker("Enable POP for:", selection: Binding(get: { pop.accessWindow ?? "disabled" }, set: { pop.accessWindow = $0 })) {
                        Text("Disabled").tag("disabled")
                        Text("All mail").tag("allMail")
                        Text("Mail that arrives from now on").tag("fromNowOn")
                    }
                    Picker("When messages are accessed with POP:", selection: Binding(get: { pop.disposition ?? "leaveInInbox" }, set: { pop.disposition = $0 })) {
                        Text("Keep in Inbox").tag("leaveInInbox")
                        Text("Mark as read").tag("markRead")
                        Text("Archive").tag("archive")
                        Text("Delete").tag("trash")
                    }
                    .disabled(pop.accessWindow == "disabled" || pop.accessWindow == nil)
                }
                HStack {
                    if saved { Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                    Spacer()
                    Button("Save Changes") { Task { await save() } }.keyboardShortcut(.defaultAction)
                }
            }
            .formStyle(.grouped)
        }
        .task(id: accountID) { await load() }
    }

    private func dispositionName(_ d: String?) -> String {
        switch d {
        case "archive": "archive Gmail’s copy"
        case "trash": "delete Gmail’s copy"
        case "markRead": "mark Gmail’s copy as read"
        default: "keep Gmail’s copy in the Inbox"
        }
    }

    private func load() async {
        guard let a = model.account(accountID) else { return }
        loading = true
        defer { loading = false }
        do {
            async let f = a.api.autoForwarding()
            async let ad = a.api.forwardingAddresses()
            async let i = a.api.imap()
            async let p = a.api.pop()
            (forwarding, addresses, imap, pop) = try await (f, ad, i, p)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() async {
        guard let a = model.account(accountID) else { return }
        do {
            imap = try await a.api.updateImap(imap)
            pop = try await a.api.updatePop(pop)
            error = nil
            saved = true
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            saved = false
        } catch {
            self.error = error.localizedDescription
        }
    }
}
