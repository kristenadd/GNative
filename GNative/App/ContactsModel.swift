import AppKit
import Foundation
import Observation

/// One contact from one account.
struct ContactRef: Identifiable, Hashable {
    let accountID: String
    var person: GPerson

    var id: String { "\(accountID)|\(person.resourceName)" }
}

/// Which contacts the list shows.
enum ContactFilter: Hashable {
    case all
    case account(String)
    case group(account: String, resourceName: String)
}

/// The editable form of a contact.
struct ContactDraft: Identifiable {
    struct Field: Identifiable, Hashable {
        let id = UUID()
        var label: String
        var value: String
    }

    struct Address: Identifiable, Hashable {
        let id = UUID()
        var label = "home"
        var street = ""
        var city = ""
        var region = ""
        var postalCode = ""
        var country = ""

        var isEmpty: Bool { [street, city, region, postalCode, country].allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
    }

    static let emailLabels = ["home", "work", "other"]
    static let phoneLabels = ["mobile", "home", "work", "main", "homeFax", "workFax", "other"]
    static let addressLabels = ["home", "work", "other"]
    static let urlLabels = ["homePage", "work", "blog", "profile", "other"]

    let id = UUID()
    var existing: ContactRef?
    var accountID: String
    var givenName = ""
    var familyName = ""
    var company = ""
    var jobTitle = ""
    var emails: [Field] = []
    var phones: [Field] = []
    var addresses: [Address] = []
    var urls: [Field] = []
    var hasBirthday = false
    var birthday = Date()
    /// Google allows birthdays without a year; keep it that way unless there was one.
    var birthdayHasYear = true
    var notes = ""

    init(accountID: String) {
        self.accountID = accountID
        emails = [Field(label: "home", value: "")]
        phones = [Field(label: "mobile", value: "")]
    }

    init(editing ref: ContactRef) {
        existing = ref
        accountID = ref.accountID
        let p = ref.person
        givenName = p.name?.givenName ?? ""
        familyName = p.name?.familyName ?? ""
        if givenName.isEmpty, familyName.isEmpty, let display = p.name?.displayName { givenName = display }
        company = p.organization?.name ?? ""
        jobTitle = p.organization?.title ?? ""
        emails = (p.emailAddresses ?? []).map { Field(label: $0.type ?? "other", value: $0.value ?? "") }
        phones = (p.phoneNumbers ?? []).map { Field(label: $0.type ?? "other", value: $0.value ?? "") }
        addresses = (p.addresses ?? []).map {
            Address(label: $0.type ?? "home", street: $0.streetAddress ?? "", city: $0.city ?? "",
                    region: $0.region ?? "", postalCode: $0.postalCode ?? "", country: $0.country ?? "")
        }
        urls = (p.urls ?? []).map { Field(label: $0.type ?? "other", value: $0.value ?? "") }
        if let d = p.birthdays?.first?.date, let month = d.month, let day = d.day {
            hasBirthday = true
            birthdayHasYear = d.year != nil
            birthday = Calendar.current.date(from: DateComponents(year: d.year ?? 2000, month: month, day: day)) ?? Date()
        }
        notes = p.biographies?.first?.value ?? ""
    }

    var isEmpty: Bool {
        [givenName, familyName, company].allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
            && emails.allSatisfy { $0.value.isEmpty } && phones.allSatisfy { $0.value.isEmpty }
    }

    /// The person to send, starting from the existing contact so other fields stay as they were.
    func person() -> GPerson {
        var p = existing?.person ?? GPerson(resourceName: "")
        let trim: (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var name = existing?.person.name ?? GPersonName()
        name.metadata = nil
        name.displayName = nil
        name.givenName = trim(givenName)
        name.familyName = trim(familyName)
        p.names = [name]
        let org = trim(company), title = trim(jobTitle)
        p.organizations = org.isEmpty && title.isEmpty ? [] : [GPersonOrganization(name: org, title: title)]
        p.emailAddresses = emails.filter { !trim($0.value).isEmpty }.map { GPersonEmail(value: trim($0.value), type: $0.label) }
        p.phoneNumbers = phones.filter { !trim($0.value).isEmpty }.map { GPersonPhone(value: trim($0.value), type: $0.label) }
        p.addresses = addresses.filter { !$0.isEmpty }.map {
            GPersonAddress(type: $0.label, streetAddress: trim($0.street), city: trim($0.city),
                           region: trim($0.region), postalCode: trim($0.postalCode), country: trim($0.country))
        }
        p.urls = urls.filter { !trim($0.value).isEmpty }.map { GPersonURL(value: trim($0.value), type: $0.label) }
        if hasBirthday {
            let c = Calendar.current.dateComponents([.year, .month, .day], from: birthday)
            p.birthdays = [GPersonBirthday(date: GPersonDate(year: birthdayHasYear ? c.year : nil, month: c.month, day: c.day))]
        } else {
            p.birthdays = []
        }
        let n = trim(notes)
        p.biographies = n.isEmpty ? [] : [GPersonBiography(value: n, contentType: "TEXT_PLAIN")]
        return p
    }

    static func labelTitle(_ label: String) -> String {
        switch label {
        case "homePage": "homepage"
        case "homeFax": "home fax"
        case "workFax": "work fax"
        default: label
        }
    }
}

/// Google Contacts for every signed-in account, cached on disk so the list shows at once,
/// then brought up to date with the People API's sync tokens.
@MainActor @Observable
final class ContactsModel {
    var contacts: [ContactRef] = []
    var groups: [String: [GContactGroup]] = [:]
    var problems: [String: AccessProblem] = [:]
    var filter: ContactFilter = .all
    var selectedID: String?
    var searchText = ""
    var editing: ContactDraft?
    var isLoading = false
    var errorMessage: String?

    private weak var mail: MailModel?
    private var syncTokens: [String: String] = [:]
    private var started = false
    private var refreshTimer: Task<Void, Never>?

    var isDemo: Bool { mail?.isDemo ?? false }

    /// Called each time the main window appears; the cache is read only the first time.
    func attach(_ mail: MailModel) {
        guard self.mail !== mail else { return }
        self.mail = mail
        if !mail.isDemo { loadCaches() }
    }

    func startIfNeeded() {
        guard !started, let mail else { return }
        started = true
        if mail.isDemo {
            loadDemo()
            return
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.syncAll() }
        }
        refreshTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 600 * 1_000_000_000)
                await self?.syncAll()
            }
        }
        Task { await syncAll() }
    }

    // MARK: Lists

    var shown: [ContactRef] {
        var list: [ContactRef]
        switch filter {
        case .all: list = contacts
        case .account(let id): list = contacts.filter { $0.accountID == id }
        case .group(let account, let group): list = contacts.filter { $0.accountID == account && $0.person.groupResourceNames.contains(group) }
        }
        let q = searchText.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            list = list.filter { ref in
                let p = ref.person
                return p.displayName.localizedCaseInsensitiveContains(q)
                    || (p.organization?.name ?? "").localizedCaseInsensitiveContains(q)
                    || (p.emailAddresses ?? []).contains { ($0.value ?? "").localizedCaseInsensitiveContains(q) }
                    || (p.phoneNumbers ?? []).contains { ($0.value ?? "").filter(\.isNumber).contains(q.filter(\.isNumber)) && !q.filter(\.isNumber).isEmpty }
            }
        }
        return list.sorted { $0.person.sortKey.localizedStandardCompare($1.person.sortKey) == .orderedAscending }
    }

    var selected: ContactRef? { selectedID.flatMap { id in contacts.first { $0.id == id } } }

    func userGroups(_ accountID: String) -> [GContactGroup] {
        (groups[accountID] ?? []).filter(\.isUserGroup).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func count(_ filter: ContactFilter) -> Int {
        switch filter {
        case .all: contacts.count
        case .account(let id): contacts.filter { $0.accountID == id }.count
        case .group(let account, let group): contacts.filter { $0.accountID == account && $0.person.groupResourceNames.contains(group) }.count
        }
    }

    /// Contacts matching what's typed in an address field, for compose.
    func addressSuggestions(prefix: String) -> [EmailAddress] {
        let p = prefix.lowercased()
        var out: [EmailAddress] = []
        for ref in contacts {
            let name = ref.person.name?.displayName ?? ""
            for email in ref.person.emailAddresses ?? [] {
                guard let value = email.value else { continue }
                if value.lowercased().contains(p) || name.lowercased().contains(p) {
                    out.append(EmailAddress(name: name, email: value))
                }
            }
        }
        return out.sorted { $0.name.isEmpty == $1.name.isEmpty ? $0.email < $1.email : !$0.name.isEmpty }
    }

    // MARK: Sync

    func syncAll() async {
        guard let mail, !isDemo else { return }
        isLoading = true
        defer { isLoading = false }
        await withTaskGroup(of: Void.self) { group in
            for account in mail.accounts where !account.needsReauth {
                group.addTask { await self.sync(account) }
            }
        }
    }

    private func sync(_ account: Account) async {
        let api = account.peopleAPI
        let id = account.id
        do {
            let groupList = try await api.contactGroups()
            var token = syncTokens[id]
            var result: (people: [GPerson], syncToken: String?)
            do {
                result = try await api.connections(syncToken: token)
            } catch PeopleAPI.SyncError.expiredSyncToken {
                token = nil
                result = try await api.connections(syncToken: nil)
            }
            groups[id] = groupList
            if token == nil {
                contacts.removeAll { $0.accountID == id }
                contacts += result.people.filter { $0.metadata?.deleted != true }.map { ContactRef(accountID: id, person: $0) }
            } else {
                for person in result.people {
                    let key = "\(id)|\(person.resourceName)"
                    contacts.removeAll { $0.id == key }
                    if person.metadata?.deleted != true { contacts.append(ContactRef(accountID: id, person: person)) }
                }
            }
            if contacts.count != Set(contacts.map(\.id)).count { contacts = Self.unique(contacts) }
            syncTokens[id] = result.syncToken
            problems[id] = nil
            saveCache(for: id)
        } catch {
            if error.isCancellation { return }
            problems[id] = AccessProblem.from(error, account: id, service: "Google Contacts", apiID: "people.googleapis.com")
        }
    }

    // MARK: Editing

    func newContact() {
        let account: String? = switch filter {
        case .account(let id), .group(let id, _): id
        case .all: selected?.accountID ?? mail?.accounts.first?.id
        }
        guard let account else { return }
        editing = ContactDraft(accountID: account)
    }

    func save(_ draft: ContactDraft) async -> Bool {
        var person = draft.person()
        if isDemo {
            if draft.existing == nil { person.resourceName = "people/demo\(UUID().uuidString.prefix(8))" }
            let ref = ContactRef(accountID: draft.accountID, person: person)
            contacts.removeAll { $0.id == ref.id }
            contacts.append(ref)
            selectedID = ref.id
            return true
        }
        guard let api = mail?.account(draft.accountID)?.peopleAPI else { return false }
        do {
            let saved = draft.existing == nil ? try await api.create(person) : try await api.update(person)
            let ref = ContactRef(accountID: draft.accountID, person: saved)
            contacts.removeAll { $0.id == ref.id }
            contacts.append(ref)
            selectedID = ref.id
            saveCache(for: draft.accountID)
            return true
        } catch {
            errorMessage = "Couldn’t save the contact: \(error.localizedDescription)"
            return false
        }
    }

    func delete(_ ref: ContactRef) async {
        contacts.removeAll { $0.id == ref.id }
        if selectedID == ref.id { selectedID = nil }
        guard !isDemo, let api = mail?.account(ref.accountID)?.peopleAPI else { return }
        do {
            try await api.delete(resourceName: ref.person.resourceName)
            saveCache(for: ref.accountID)
        } catch {
            errorMessage = "Couldn’t delete the contact: \(error.localizedDescription)"
            await syncAll()
        }
    }

    /// Adds or removes the contact from a group (including "contactGroups/starred").
    func setMembership(_ ref: ContactRef, group: String, member: Bool) async {
        guard let i = contacts.firstIndex(where: { $0.id == ref.id }) else { return }
        var memberships = contacts[i].person.memberships ?? []
        memberships.removeAll { $0.contactGroupMembership?.contactGroupResourceName == group }
        if member { memberships.append(GPersonMembership(contactGroupMembership: .init(contactGroupResourceName: group))) }
        contacts[i].person.memberships = memberships
        guard !isDemo, let api = mail?.account(ref.accountID)?.peopleAPI else { return }
        do {
            try await api.modifyGroup(group, add: member ? [ref.person.resourceName] : [], remove: member ? [] : [ref.person.resourceName])
            saveCache(for: ref.accountID)
        } catch {
            errorMessage = "Couldn’t update the group: \(error.localizedDescription)"
        }
    }

    func createGroup(account: String, name: String) async {
        if isDemo {
            groups[account, default: []].append(GContactGroup(resourceName: "contactGroups/demo\(UUID().uuidString.prefix(6))", name: name, groupType: "USER_CONTACT_GROUP"))
            return
        }
        guard let api = mail?.account(account)?.peopleAPI else { return }
        do {
            let group = try await api.createGroup(name: name)
            groups[account, default: []].append(group)
            saveCache(for: account)
        } catch {
            errorMessage = "Couldn’t create the group: \(error.localizedDescription)"
        }
    }

    // MARK: Cache

    private struct Cache: Codable {
        var syncToken: String?
        var people: [GPerson]
        var groups: [GContactGroup]
    }

    private static var cacheDirectory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GNative/Contacts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func cacheURL(_ account: String) -> URL {
        cacheDirectory.appendingPathComponent(account.lowercased() + ".json")
    }

    /// One entry per contact, keeping the last (newest) copy. Earlier versions could save a
    /// cache with every contact repeated.
    nonisolated static func unique(_ refs: [ContactRef]) -> [ContactRef] {
        var seen = Set<String>()
        return refs.reversed().filter { seen.insert($0.id).inserted }.reversed()
    }

    private func loadCaches() {
        guard let mail else { return }
        for account in mail.accounts {
            guard let data = try? Data(contentsOf: Self.cacheURL(account.id)),
                  let cache = try? JSONDecoder().decode(Cache.self, from: data) else { continue }
            contacts.removeAll { $0.accountID == account.id }
            contacts += Self.unique(cache.people.map { ContactRef(accountID: account.id, person: $0) })
            groups[account.id] = cache.groups
            syncTokens[account.id] = cache.syncToken
        }
    }

    private func saveCache(for account: String) {
        let cache = Cache(syncToken: syncTokens[account],
                          people: Self.unique(contacts.filter { $0.accountID == account }).map(\.person),
                          groups: groups[account] ?? [])
        let url = Self.cacheURL(account)
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(cache) { try? data.write(to: url, options: .atomic) }
        }
    }

    /// Forgets an account's contacts (when the account is removed).
    func removeAccount(_ id: String) {
        contacts.removeAll { $0.accountID == id }
        groups[id] = nil
        syncTokens[id] = nil
        problems[id] = nil
        try? FileManager.default.removeItem(at: Self.cacheURL(id))
    }

    // MARK: Demo

    private func loadDemo() {
        guard let mail else { return }
        let people: [(String, String, String, String, String)] = [
            ("Alex", "Rivera", "alex@example.org", "(555) 201-3344", "Rivera Design"),
            ("Priya", "Patel", "priya@example.com", "(555) 410-2290", "Acme Corp"),
            ("Jordan", "Kim", "jordan@example.com", "(555) 778-1203", "Acme Corp"),
            ("Sam", "Lee", "sam@example.com", "(555) 332-9811", ""),
            ("Mom", "", "mom@example.net", "(555) 600-1000", ""),
            ("Taylor", "Nguyen", "taylor@example.com", "(555) 902-4471", "Northwind"),
            ("Chris", "Okafor", "chris@example.com", "(555) 213-6650", "Contoso"),
            ("Morgan", "Silva", "morgan@example.com", "(555) 118-0042", ""),
        ]
        for (i, account) in mail.accounts.enumerated() {
            let groupName = i == 0 ? "Family" : "Clients"
            let group = GContactGroup(resourceName: "contactGroups/demo\(i)", name: groupName, groupType: "USER_CONTACT_GROUP")
            groups[account.id] = [group, GContactGroup(resourceName: "contactGroups/starred", name: "starred", groupType: "SYSTEM_CONTACT_GROUP")]
            for (j, p) in people.enumerated() where (j + i) % 2 == 0 || i == 0 {
                var person = GPerson(resourceName: "people/demo\(i)_\(j)")
                person.names = [GPersonName(displayName: "\(p.0) \(p.1)".trimmingCharacters(in: .whitespaces), givenName: p.0, familyName: p.1)]
                person.emailAddresses = [GPersonEmail(value: p.2, type: "home")]
                person.phoneNumbers = [GPersonPhone(value: p.3, type: "mobile")]
                if !p.4.isEmpty { person.organizations = [GPersonOrganization(name: p.4, title: j % 2 == 0 ? "Designer" : "Engineer")] }
                if j == 1 { person.addresses = [GPersonAddress(type: "work", streetAddress: "1 Infinite Loop", city: "Cupertino", region: "CA", postalCode: "95014", country: "USA")] }
                if j == 0 { person.birthdays = [GPersonBirthday(date: GPersonDate(year: 1990, month: 4, day: 12))] }
                var memberships = [GPersonMembership(contactGroupMembership: .init(contactGroupResourceName: "contactGroups/myContacts"))]
                if j % 3 == 0 { memberships.append(GPersonMembership(contactGroupMembership: .init(contactGroupResourceName: group.resourceName))) }
                if j == 4 { memberships.append(GPersonMembership(contactGroupMembership: .init(contactGroupResourceName: "contactGroups/starred"))) }
                person.memberships = memberships
                contacts.append(ContactRef(accountID: account.id, person: person))
            }
        }
    }
}
