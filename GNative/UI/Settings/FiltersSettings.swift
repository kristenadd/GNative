import SwiftUI

struct FiltersSettings: View {
    @Environment(MailModel.self) private var model
    @State private var accountID = ""
    @State private var filters: [GFilter] = []
    @State private var loading = false
    @State private var error: String?
    @State private var selection: String?
    @State private var editing: FilterEditRequest?
    @State private var prefill = FilterPrefill.shared

    var body: some View {
        AccountPane(accountID: $accountID, loading: loading && filters.isEmpty, error: error) { account in
            VStack(alignment: .leading, spacing: 0) {
                Table(filters.map(FilterRow.init), selection: $selection) {
                    TableColumn("When a message…") { row in
                        Text(FilterDescriber.criteria(row.filter)).lineLimit(2)
                    }
                    TableColumn("Do this") { row in
                        Text(FilterDescriber.actions(row.filter, account: account)).lineLimit(2)
                    }
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let id = ids.first, let f = filters.first(where: { $0.id == id }) {
                        Button("Edit…") { editing = FilterEditRequest(account: account, filter: f) }
                        Button("Duplicate…") { var c = f; c.id = nil; editing = FilterEditRequest(account: account, filter: c) }
                        Button("Delete", role: .destructive) { Task { await delete(f, account: account) } }
                    }
                } primaryAction: { ids in
                    if let id = ids.first, let f = filters.first(where: { $0.id == id }) {
                        editing = FilterEditRequest(account: account, filter: f)
                    }
                }
                HStack(spacing: 0) {
                    Button { editing = FilterEditRequest(account: account, filter: GFilter(criteria: .init(), action: .init())) } label: {
                        Image(systemName: "plus").frame(width: 24, height: 20)
                    }
                    Button {
                        if let f = filters.first(where: { $0.id == selection }) { Task { await delete(f, account: account) } }
                    } label: { Image(systemName: "minus").frame(width: 24, height: 20) }
                    .disabled(selection == nil)
                    Button("Edit…") {
                        if let f = filters.first(where: { $0.id == selection }) { editing = FilterEditRequest(account: account, filter: f) }
                    }
                    .disabled(selection == nil)
                    .padding(.leading, 6)
                    Spacer()
                    Text("\(filters.count) filters").font(.caption).foregroundStyle(.secondary)
                    Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }.padding(.leading, 6)
                }
                .buttonStyle(.borderless)
                .padding(.top, 6)
            }
        }
        .task(id: accountID) { await load() }
        .sheet(item: $editing) { req in
            FilterEditor(account: req.account, original: req.filter) { saved in
                Task { await load() }
                selection = saved.id
            }
        }
        .onChange(of: prefill.request) { consumePrefill() }
        .onAppear { consumePrefill() }
    }

    private func consumePrefill() {
        guard let req = prefill.request, let account = model.account(req.accountID) else { return }
        prefill.request = nil
        accountID = account.id
        editing = FilterEditRequest(account: account, filter: GFilter(criteria: .init(from: req.from, subject: req.subject), action: .init()))
    }

    private func load() async {
        guard let account = model.account(accountID) else { return }
        loading = true
        defer { loading = false }
        do {
            filters = try await account.api.filters()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete(_ f: GFilter, account: Account) async {
        guard let id = f.id else { return }
        do {
            try await account.api.deleteFilter(id: id)
            filters.removeAll { $0.id == id }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct FilterRow: Identifiable {
    let filter: GFilter
    var id: String { filter.id ?? "" }
}

struct FilterEditRequest: Identifiable {
    let id = UUID()
    let account: Account
    let filter: GFilter
}

@MainActor enum FilterDescriber {
    static func criteria(_ f: GFilter) -> String {
        guard let c = f.criteria else { return "Any message" }
        var parts: [String] = []
        if let v = c.from, !v.isEmpty { parts.append("From \(v)") }
        if let v = c.to, !v.isEmpty { parts.append("To \(v)") }
        if let v = c.subject, !v.isEmpty { parts.append("Subject “\(v)”") }
        if let v = c.query, !v.isEmpty { parts.append("Has “\(v)”") }
        if let v = c.negatedQuery, !v.isEmpty { parts.append("Doesn’t have “\(v)”") }
        if c.hasAttachment == true { parts.append("Has attachment") }
        if let s = c.size, s > 0 { parts.append("\(c.sizeComparison == "smaller" ? "Smaller" : "Larger") than \(formatBytes(s))") }
        return parts.isEmpty ? "Any message" : parts.joined(separator: ", ")
    }

    static func actions(_ f: GFilter, account: Account) -> String {
        guard let a = f.action else { return "Nothing" }
        var parts: [String] = []
        let add = a.addLabelIds ?? []
        let remove = a.removeLabelIds ?? []
        if remove.contains("INBOX") { parts.append("Skip Inbox") }
        if remove.contains("UNREAD") { parts.append("Mark as read") }
        if add.contains("STARRED") { parts.append("Star") }
        if add.contains("TRASH") { parts.append("Delete") }
        if remove.contains("SPAM") { parts.append("Never send to Spam") }
        if add.contains("IMPORTANT") { parts.append("Always important") }
        if remove.contains("IMPORTANT") { parts.append("Never important") }
        for id in add where !["STARRED", "TRASH", "IMPORTANT", "INBOX", "UNREAD"].contains(id) {
            if id.hasPrefix("CATEGORY_") { parts.append("Categorize as \(id.dropFirst(9).capitalized)") }
            else { parts.append("Label “\(account.label(id)?.name ?? id)”") }
        }
        if let fwd = a.forward, !fwd.isEmpty { parts.append("Forward to \(fwd)") }
        return parts.isEmpty ? "Nothing" : parts.joined(separator: ", ")
    }
}

/// Native editor for Gmail filters. Gmail filters can't be updated in place,
/// so saving an existing filter creates the new one and then deletes the old one.
struct FilterEditor: View {
    @Environment(\.dismiss) private var dismiss
    let account: Account
    let original: GFilter
    var onSave: (GFilter) -> Void

    @State private var from = ""
    @State private var to = ""
    @State private var subject = ""
    @State private var hasWords = ""
    @State private var doesntHave = ""
    @State private var hasAttachment = false
    @State private var excludeChats = false
    @State private var sizeEnabled = false
    @State private var sizeComparison = "larger"
    @State private var sizeMB = 5.0

    @State private var skipInbox = false
    @State private var markRead = false
    @State private var star = false
    @State private var applyLabel = ""
    @State private var forwardTo = ""
    @State private var delete = false
    @State private var neverSpam = false
    @State private var important = "" // "", "always", "never"
    @State private var category = ""

    @State private var forwardingAddresses: [GForwardingAddress] = []
    @State private var matchCount: Int?
    @State private var testing = false
    @State private var saving = false
    @State private var error: String?

    private var isNew: Bool { original.id == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section("When a message arrives that matches") {
                    TextField("From:", text: $from, prompt: Text("someone@example.com or example.com"))
                    TextField("To:", text: $to)
                    TextField("Subject:", text: $subject)
                    TextField("Has the words:", text: $hasWords)
                    TextField("Doesn’t have:", text: $doesntHave)
                    HStack {
                        Toggle("Size", isOn: $sizeEnabled)
                        Picker("", selection: $sizeComparison) {
                            Text("greater than").tag("larger")
                            Text("less than").tag("smaller")
                        }
                        .labelsHidden().fixedSize().disabled(!sizeEnabled)
                        TextField("", value: $sizeMB, format: .number).frame(width: 60).disabled(!sizeEnabled)
                        Text("MB")
                    }
                    Toggle("Has attachment", isOn: $hasAttachment)
                    Toggle("Don’t include chats", isOn: $excludeChats)
                    HStack {
                        Button("Test Search") { Task { await test() } }
                            .disabled(builtFilter.searchQuery.isEmpty)
                        if testing { ProgressView().controlSize(.small) }
                        if let matchCount {
                            Text(matchCount == 0 ? "No matching messages" : "About \(matchCount) matching messages")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Do the following") {
                    Toggle("Skip the Inbox (Archive it)", isOn: $skipInbox)
                    Toggle("Mark as read", isOn: $markRead)
                    Toggle("Star it", isOn: $star)
                    Picker("Apply the label:", selection: $applyLabel) {
                        Text("None").tag("")
                        ForEach(account.labels.filter { !$0.isSystem }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { l in
                            Text(l.name).tag(l.id)
                        }
                    }
                    Picker("Forward it to:", selection: $forwardTo) {
                        Text("Don’t forward").tag("")
                        ForEach(forwardingAddresses.filter { $0.verificationStatus == "accepted" }) { Text($0.forwardingEmail).tag($0.forwardingEmail) }
                        if !forwardTo.isEmpty && !forwardingAddresses.contains(where: { $0.forwardingEmail == forwardTo }) {
                            Text(forwardTo).tag(forwardTo)
                        }
                    }
                    Toggle("Delete it", isOn: $delete)
                    Toggle("Never send it to Spam", isOn: $neverSpam)
                    Picker("Importance:", selection: $important) {
                        Text("Leave as is").tag("")
                        Text("Always mark as important").tag("always")
                        Text("Never mark as important").tag("never")
                    }
                    Picker("Categorize as:", selection: $category) {
                        Text("Don’t categorize").tag("")
                        ForEach(["PRIMARY", "SOCIAL", "UPDATES", "FORUMS", "PROMOTIONS"], id: \.self) { Text($0.capitalized).tag("CATEGORY_\($0)") }
                    }
                }
            }
            .formStyle(.grouped)

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).padding(.horizontal, 20)
            }
            HStack {
                if !isNew {
                    Text("Saving replaces the filter in Gmail.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Create Filter" : "Save") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || builtFilter.searchQuery.isEmpty || !hasAction)
            }
            .padding(16)
        }
        .frame(width: 560, height: 470)
        .onAppear(perform: populate)
        .task { forwardingAddresses = (try? await account.api.forwardingAddresses()) ?? [] }
    }

    private var hasAction: Bool {
        skipInbox || markRead || star || !applyLabel.isEmpty || !forwardTo.isEmpty || delete || neverSpam || !important.isEmpty || !category.isEmpty
    }

    private func populate() {
        let c = original.criteria ?? .init()
        from = c.from ?? ""; to = c.to ?? ""; subject = c.subject ?? ""
        hasWords = c.query ?? ""; doesntHave = c.negatedQuery ?? ""
        hasAttachment = c.hasAttachment ?? false
        excludeChats = c.excludeChats ?? false
        if let s = c.size, s > 0 { sizeEnabled = true; sizeMB = Double(s) / 1_048_576; sizeComparison = c.sizeComparison ?? "larger" }
        let a = original.action ?? .init()
        let add = a.addLabelIds ?? [], remove = a.removeLabelIds ?? []
        skipInbox = remove.contains("INBOX")
        markRead = remove.contains("UNREAD")
        star = add.contains("STARRED")
        delete = add.contains("TRASH")
        neverSpam = remove.contains("SPAM")
        important = add.contains("IMPORTANT") ? "always" : remove.contains("IMPORTANT") ? "never" : ""
        category = add.first { $0.hasPrefix("CATEGORY_") } ?? ""
        applyLabel = add.first { id in account.label(id).map { !$0.isSystem } ?? false } ?? ""
        forwardTo = a.forward ?? ""
    }

    private var builtFilter: GFilter {
        func nonEmpty(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? nil : t
        }
        var add: [String] = []
        var remove: [String] = []
        if skipInbox { remove.append("INBOX") }
        if markRead { remove.append("UNREAD") }
        if star { add.append("STARRED") }
        if !applyLabel.isEmpty { add.append(applyLabel) }
        if delete { add.append("TRASH") }
        if neverSpam { remove.append("SPAM") }
        if important == "always" { add.append("IMPORTANT") }
        if important == "never" { remove.append("IMPORTANT") }
        if !category.isEmpty { add.append(category) }
        return GFilter(
            id: nil,
            criteria: .init(
                from: nonEmpty(from), to: nonEmpty(to), subject: nonEmpty(subject),
                query: nonEmpty(hasWords), negatedQuery: nonEmpty(doesntHave),
                hasAttachment: hasAttachment ? true : nil,
                excludeChats: excludeChats ? true : nil,
                size: sizeEnabled ? Int(sizeMB * 1_048_576) : nil,
                sizeComparison: sizeEnabled ? sizeComparison : nil
            ),
            action: .init(addLabelIds: add.isEmpty ? nil : add, removeLabelIds: remove.isEmpty ? nil : remove,
                          forward: forwardTo.isEmpty ? nil : forwardTo)
        )
    }

    private func test() async {
        testing = true
        defer { testing = false }
        let list = try? await account.api.listMessages(labelId: nil, query: builtFilter.searchQuery, maxResults: 500)
        matchCount = list.map { $0.resultSizeEstimate ?? $0.messages?.count ?? 0 }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            let created = try await account.api.createFilter(builtFilter)
            if let oldID = original.id { try await account.api.deleteFilter(id: oldID) }
            onSave(created)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
