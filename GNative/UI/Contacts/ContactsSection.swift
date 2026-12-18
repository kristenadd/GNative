import SwiftUI

/// Contacts: groups, an alphabetical list, and the selected contact's card.
struct ContactsSection: View {
    @Environment(ContactsModel.self) private var contacts
    @Environment(MailModel.self) private var mail
    @State private var confirmDelete = false

    var body: some View {
        @Bindable var contacts = contacts
        NavigationSplitView {
            ContactsSidebar()
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 320)
        } content: {
            VStack(spacing: 0) {
                AccessBanner(problems: contacts.problems.values.sorted { $0.account < $1.account }) {
                    Task { await contacts.syncAll() }
                }
                ContactsList()
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 420)
        } detail: {
            if let ref = contacts.selected {
                ContactCard(ref: ref)
            } else {
                ContentUnavailableView("No Contact Selected", systemImage: "person.crop.circle")
            }
        }
        .navigationTitle("Contacts")
        .searchable(text: $contacts.searchText, placement: .toolbar, prompt: "Search Contacts")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { contacts.newContact() } label: { Label("New Contact", systemImage: "plus") }
                    .help("New contact (⌘N)")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    if let ref = contacts.selected { contacts.editing = ContactDraft(editing: ref) }
                } label: { Label("Edit", systemImage: "pencil") }
                    .help("Edit contact")
                    .disabled(contacts.selected == nil)
                Button { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                    .help("Delete contact")
                    .disabled(contacts.selected == nil)
            }
        }
        .sheet(item: $contacts.editing) { draft in
            ContactEditor(draft: draft)
        }
        .confirmationDialog("Delete “\(contacts.selected?.person.displayName ?? "")”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                if let ref = contacts.selected { Task { await contacts.delete(ref) } }
            }
        } message: {
            Text("The contact is removed from Google Contacts on all your devices.")
        }
        .alert("Contacts", isPresented: Binding(get: { contacts.errorMessage != nil }, set: { if !$0 { contacts.errorMessage = nil } })) {
            Button("OK") { contacts.errorMessage = nil }
        } message: {
            Text(contacts.errorMessage ?? "")
        }
        .onDeleteCommand { if contacts.selected != nil { confirmDelete = true } }
        .onAppear { contacts.startIfNeeded() }
    }
}

struct ContactsSidebar: View {
    @Environment(ContactsModel.self) private var contacts
    @Environment(MailModel.self) private var mail
    @State private var newGroupAccount: String?
    @State private var newGroupName = ""

    var body: some View {
        @Bindable var contacts = contacts
        List(selection: Binding<ContactFilter?>(get: { contacts.filter }, set: { contacts.filter = $0 ?? .all })) {
            Section {
                row("All Contacts", "person.2", .all)
            }
            ForEach(mail.accounts) { account in
                Section(account.email) {
                    row("All", "person.crop.rectangle.stack", .account(account.id))
                    row("Starred", "star", .group(account: account.id, resourceName: "contactGroups/starred"))
                    ForEach(contacts.userGroups(account.id), id: \.resourceName) { group in
                        row(group.title, "folder", .group(account: account.id, resourceName: group.resourceName))
                    }
                }
                .contextMenu {
                    Button("New Group…") { newGroupAccount = account.id }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { SidebarBottomBar() }
        .alert("New Group", isPresented: Binding(get: { newGroupAccount != nil }, set: { if !$0 { newGroupAccount = nil } })) {
            TextField("Name", text: $newGroupName)
            Button("Create") {
                if let account = newGroupAccount, !newGroupName.isEmpty {
                    let name = newGroupName
                    Task { await contacts.createGroup(account: account, name: name) }
                }
                newGroupName = ""
            }
            Button("Cancel", role: .cancel) { newGroupName = "" }
        }
    }

    private func row(_ title: String, _ icon: String, _ filter: ContactFilter) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            Text("\(contacts.count(filter))").font(.caption).foregroundStyle(.tertiary).monospacedDigit()
        }
        .tag(filter)
    }
}

struct ContactsList: View {
    @Environment(ContactsModel.self) private var contacts

    var body: some View {
        @Bindable var contacts = contacts
        let shown = contacts.shown
        let sections = Dictionary(grouping: shown) { ref -> String in
            let first = ref.person.sortKey.first.map { String($0).uppercased() } ?? "#"
            return first.rangeOfCharacter(from: .letters) == nil ? "#" : first
        }
        let letters = sections.keys.sorted { $0 == "#" ? false : ($1 == "#" ? true : $0 < $1) }
        List(selection: $contacts.selectedID) {
            ForEach(letters, id: \.self) { letter in
                Section(letter) {
                    ForEach(sections[letter] ?? []) { ref in
                        ContactRow(ref: ref).tag(ref.id)
                    }
                }
            }
        }
        .overlay {
            if shown.isEmpty {
                if contacts.isLoading {
                    ProgressView()
                } else {
                    ContentUnavailableView(contacts.searchText.isEmpty ? "No Contacts" : "No Results", systemImage: "person.crop.circle")
                }
            }
        }
    }
}

private struct ContactRow: View {
    let ref: ContactRef

    var body: some View {
        let p = ref.person
        HStack(spacing: 8) {
            ContactAvatar(person: p, size: 26)
            VStack(alignment: .leading, spacing: 0) {
                nameText(p)
                if p.name?.displayName == nil, let org = p.organization?.name, !org.isEmpty, p.displayName != org {
                    Text(org).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if p.isStarred { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow) }
        }
        .padding(.vertical, 1)
    }

    /// "First **Last**", like Contacts.
    private func nameText(_ p: GPerson) -> Text {
        let given = p.name?.givenName ?? ""
        let family = p.name?.familyName ?? ""
        if given.isEmpty && family.isEmpty { return Text(p.displayName).fontWeight(.semibold) }
        return Text(given.isEmpty ? "" : given + " ") + Text(family).fontWeight(.semibold)
    }
}

struct ContactAvatar: View {
    let person: GPerson
    var size: CGFloat = 36

    var body: some View {
        Group {
            if let url = person.photoURL {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    initials
                }
            } else {
                initials
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private var initials: some View {
        let given = person.name?.givenName?.first.map(String.init) ?? ""
        let family = person.name?.familyName?.first.map(String.init) ?? ""
        let letters = (given + family).isEmpty ? String(person.displayName.prefix(1)) : given + family
        return Circle()
            .fill(LinearGradient(colors: [Color(white: 0.62), Color(white: 0.48)], startPoint: .top, endPoint: .bottom))
            .overlay(Text(letters.uppercased()).font(.system(size: size * 0.4, weight: .medium)).foregroundStyle(.white))
    }
}

/// The contact's card, laid out like Contacts.
struct ContactCard: View {
    @Environment(ContactsModel.self) private var contacts
    @Environment(MailModel.self) private var mail
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL
    let ref: ContactRef

    var body: some View {
        let p = ref.person
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 8) {
                    ContactAvatar(person: p, size: 96)
                    Text(p.displayName).font(.system(size: 24, weight: .semibold)).textSelection(.enabled)
                    if let org = p.organization, (org.name ?? "").isEmpty == false || (org.title ?? "").isEmpty == false {
                        Text([org.title, org.name].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ", "))
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 14) {
                        action("envelope.fill", "mail", enabled: p.emailAddresses?.first?.value != nil) { compose(to: p.emailAddresses?.first?.value) }
                        action("phone.fill", "call", enabled: p.phoneNumbers?.first?.value != nil) { open("tel:", p.phoneNumbers?.first?.value) }
                        action("video.fill", "video", enabled: p.phoneNumbers?.first?.value != nil || p.emailAddresses?.first?.value != nil) {
                            open("facetime:", p.phoneNumbers?.first?.value ?? p.emailAddresses?.first?.value)
                        }
                        action(p.isStarred ? "star.fill" : "star", p.isStarred ? "starred" : "star", enabled: true) {
                            Task { await contacts.setMembership(ref, group: "contactGroups/starred", member: !p.isStarred) }
                        }
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)

                Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 12) {
                    ForEach(p.phoneNumbers ?? [], id: \.self) { phone in
                        field(phone.formattedType ?? ContactDraft.labelTitle(phone.type ?? "phone")) {
                            Button(phone.value ?? "") { open("tel:", phone.value) }.buttonStyle(.link)
                        }
                    }
                    ForEach(p.emailAddresses ?? [], id: \.self) { email in
                        field(email.formattedType ?? email.type ?? "email") {
                            Button(email.value ?? "") { compose(to: email.value) }.buttonStyle(.link)
                        }
                    }
                    ForEach(p.addresses ?? [], id: \.self) { address in
                        field(address.formattedType ?? address.type ?? "address") {
                            Button {
                                var comps = URLComponents(string: "http://maps.apple.com/")!
                                comps.queryItems = [URLQueryItem(name: "q", value: Self.addressText(address))]
                                if let url = comps.url { openURL(url) }
                            } label: {
                                Text(Self.addressText(address)).multilineTextAlignment(.leading)
                            }
                            .buttonStyle(.link)
                        }
                    }
                    ForEach(p.urls ?? [], id: \.self) { url in
                        field(url.formattedType ?? ContactDraft.labelTitle(url.type ?? "url")) {
                            if let value = url.value, let link = URL(string: value.contains("://") ? value : "https://\(value)") {
                                Link(value, destination: link)
                            }
                        }
                    }
                    if let birthday = p.birthdays?.first, let text = Self.birthdayText(birthday) {
                        field("birthday") { Text(text).textSelection(.enabled) }
                    }
                    let groups = p.groupResourceNames.compactMap { name in contacts.userGroups(ref.accountID).first { $0.resourceName == name }?.title }
                    if !groups.isEmpty {
                        field("groups") { Text(groups.joined(separator: ", ")) }
                    }
                    if let notes = p.biographies?.first?.value, !notes.isEmpty {
                        field("notes") { Text(notes).textSelection(.enabled) }
                    }
                    field("account") { Text(ref.accountID).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: 520, alignment: .leading)
                .padding(.horizontal, 24)

                HStack {
                    Menu("Groups") {
                        ForEach(contacts.userGroups(ref.accountID), id: \.resourceName) { group in
                            let member = p.groupResourceNames.contains(group.resourceName)
                            Button {
                                Task { await contacts.setMembership(ref, group: group.resourceName, member: !member) }
                            } label: {
                                if member { Label(group.title, systemImage: "checkmark") } else { Text(group.title) }
                            }
                        }
                    }
                    .fixedSize()
                    Button("Edit") { contacts.editing = ContactDraft(editing: ref) }
                }
                .padding(.bottom, 20)
            }
            .padding(.top, 28)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 90, alignment: .trailing)
                .gridColumnAlignment(.trailing)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 13))
    }

    private func action(_ icon: String, _ title: String, enabled: Bool, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .foregroundStyle(enabled ? .white : .secondary)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(enabled ? Color.accentColor : Color.primary.opacity(0.1)))
                Text(title).font(.caption).foregroundStyle(enabled ? .primary : .secondary)
            }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func compose(to email: String?) {
        guard let email else { return }
        let id = mail.newDraft(accountID: ref.accountID)
        mail.drafts[id]?.to = MIMEBuilder.formatAddress(EmailAddress(name: ref.person.name?.displayName ?? "", email: email)) + ", "
        openWindow(id: "compose", value: id)
    }

    private func open(_ scheme: String, _ value: String?) {
        guard let value else { return }
        let cleaned = scheme == "tel:" ? value.filter { $0.isNumber || $0 == "+" } : value
        if let url = URL(string: scheme + cleaned) { openURL(url) }
    }

    static func addressText(_ a: GPersonAddress) -> String {
        if let f = a.formattedValue, !f.isEmpty { return f }
        let line2 = [a.city, a.region, a.postalCode].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " ")
        return [a.streetAddress, a.extendedAddress, line2, a.country].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: "\n")
    }

    static func birthdayText(_ b: GPersonBirthday) -> String? {
        if let d = b.date, let month = d.month, let day = d.day {
            let date = Calendar.current.date(from: DateComponents(year: d.year ?? 2000, month: month, day: day)) ?? Date()
            return d.year == nil ? date.formatted(.dateTime.month(.wide).day()) : date.formatted(date: .long, time: .omitted)
        }
        return b.text
    }
}

/// New or edited contact.
struct ContactEditor: View {
    @Environment(ContactsModel.self) private var contacts
    @Environment(MailModel.self) private var mail
    @Environment(\.dismiss) private var dismiss
    @State var draft: ContactDraft
    @State private var saving = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("First name", text: $draft.givenName)
                    TextField("Last name", text: $draft.familyName)
                    TextField("Company", text: $draft.company)
                    TextField("Job title", text: $draft.jobTitle)
                    if draft.existing == nil && mail.accounts.count > 1 {
                        Picker("Account", selection: $draft.accountID) {
                            ForEach(mail.accounts) { Text($0.email).tag($0.id) }
                        }
                    }
                }

                fieldSection("Email", fields: $draft.emails, labels: ContactDraft.emailLabels, prompt: "name@example.com", add: "home")
                fieldSection("Phone", fields: $draft.phones, labels: ContactDraft.phoneLabels, prompt: "Phone", add: "mobile")

                Section("Address") {
                    ForEach($draft.addresses) { $address in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Picker("", selection: $address.label) {
                                    ForEach(ContactDraft.addressLabels, id: \.self) { Text($0).tag($0) }
                                }
                                .labelsHidden()
                                .fixedSize()
                                Spacer()
                                Button { draft.addresses.removeAll { $0.id == address.id } } label: {
                                    Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                                }
                                .buttonStyle(.plain)
                            }
                            TextField("Street", text: $address.street)
                            HStack {
                                TextField("City", text: $address.city)
                                TextField("State", text: $address.region).frame(width: 70)
                                TextField("ZIP", text: $address.postalCode).frame(width: 80)
                            }
                            TextField("Country", text: $address.country)
                        }
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                    }
                    Button { draft.addresses.append(ContactDraft.Address()) } label: { Label("Add Address", systemImage: "plus.circle.fill") }
                        .buttonStyle(.link)
                }

                fieldSection("URL", fields: $draft.urls, labels: ContactDraft.urlLabels, prompt: "example.com", add: "homePage")

                Section {
                    Toggle("Birthday", isOn: $draft.hasBirthday)
                    if draft.hasBirthday {
                        DatePicker("Date", selection: $draft.birthday, displayedComponents: .date)
                    }
                }

                Section("Notes") {
                    TextEditor(text: $draft.notes).frame(minHeight: 60)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(draft.existing == nil ? "Add Contact" : "Save") {
                    saving = true
                    Task {
                        let ok = await contacts.save(draft)
                        saving = false
                        if ok { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(saving || draft.isEmpty)
            }
            .padding(14)
        }
        .frame(width: 480, height: 640)
    }

    private func fieldSection(_ title: String, fields: Binding<[ContactDraft.Field]>, labels: [String], prompt: String, add: String) -> some View {
        Section(title) {
            ForEach(fields) { $field in
                HStack {
                    Picker("", selection: $field.label) {
                        ForEach(Array(Set(labels + [field.label])).sorted { (labels.firstIndex(of: $0) ?? 99) < (labels.firstIndex(of: $1) ?? 99) }, id: \.self) {
                            Text(ContactDraft.labelTitle($0)).tag($0)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 110)
                    TextField("", text: $field.value, prompt: Text(prompt))
                        .labelsHidden()
                    Button { fields.wrappedValue.removeAll { $0.id == field.id } } label: {
                        Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                }
            }
            Button { fields.wrappedValue.append(ContactDraft.Field(label: add, value: "")) } label: {
                Label("Add \(title)", systemImage: "plus.circle.fill")
            }
            .buttonStyle(.link)
        }
    }
}
