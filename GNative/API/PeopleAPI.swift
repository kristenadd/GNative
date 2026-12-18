import Foundation

// MARK: - Models

struct GFieldMetadata: Codable, Hashable, Sendable {
    var primary: Bool?
}

struct GPersonName: Codable, Hashable, Sendable {
    var metadata: GFieldMetadata?
    var displayName: String?
    var givenName: String?
    var familyName: String?
    var middleName: String?
    var honorificPrefix: String?
    var honorificSuffix: String?
}

struct GPersonEmail: Codable, Hashable, Sendable {
    var metadata: GFieldMetadata?
    var value: String?
    var type: String?
    var formattedType: String?
}

struct GPersonPhone: Codable, Hashable, Sendable {
    var metadata: GFieldMetadata?
    var value: String?
    var type: String?
    var formattedType: String?
}

struct GPersonAddress: Codable, Hashable, Sendable {
    var metadata: GFieldMetadata?
    var formattedValue: String?
    var type: String?
    var formattedType: String?
    var streetAddress: String?
    var extendedAddress: String?
    var city: String?
    var region: String?
    var postalCode: String?
    var country: String?
}

struct GPersonOrganization: Codable, Hashable, Sendable {
    var metadata: GFieldMetadata?
    var name: String?
    var title: String?
    var department: String?
}

struct GPersonDate: Codable, Hashable, Sendable {
    var year: Int?
    var month: Int?
    var day: Int?
}

struct GPersonBirthday: Codable, Hashable, Sendable {
    var metadata: GFieldMetadata?
    var date: GPersonDate?
    var text: String?
}

struct GPersonBiography: Codable, Hashable, Sendable {
    var metadata: GFieldMetadata?
    var value: String?
    var contentType: String?
}

struct GPersonURL: Codable, Hashable, Sendable {
    var metadata: GFieldMetadata?
    var value: String?
    var type: String?
    var formattedType: String?
}

struct GPersonPhoto: Codable, Hashable, Sendable {
    var metadata: GFieldMetadata?
    var url: String?
    var isDefault: Bool?

    enum CodingKeys: String, CodingKey {
        case metadata, url
        case isDefault = "default"
    }
}

struct GPersonMembership: Codable, Hashable, Sendable {
    struct GroupMembership: Codable, Hashable, Sendable {
        var contactGroupResourceName: String?
    }
    var contactGroupMembership: GroupMembership?
}

struct GPersonMetadata: Codable, Hashable, Sendable {
    var deleted: Bool?
}

struct GPerson: Codable, Hashable, Sendable {
    var resourceName: String
    var etag: String?
    var metadata: GPersonMetadata?
    var names: [GPersonName]?
    var emailAddresses: [GPersonEmail]?
    var phoneNumbers: [GPersonPhone]?
    var addresses: [GPersonAddress]?
    var organizations: [GPersonOrganization]?
    var birthdays: [GPersonBirthday]?
    var biographies: [GPersonBiography]?
    var urls: [GPersonURL]?
    var photos: [GPersonPhoto]?
    var memberships: [GPersonMembership]?

    var name: GPersonName? { names?.first { $0.metadata?.primary == true } ?? names?.first }
    var organization: GPersonOrganization? { organizations?.first }

    var displayName: String {
        if let n = name?.displayName, !n.isEmpty { return n }
        if let org = organization?.name, !org.isEmpty { return org }
        if let email = emailAddresses?.first?.value { return email }
        if let phone = phoneNumbers?.first?.value { return phone }
        return "No Name"
    }

    /// Sort key: family name first, like Contacts' default "Last, First" ordering.
    var sortKey: String {
        let family = name?.familyName ?? ""
        let given = name?.givenName ?? ""
        let key = family.isEmpty ? (given.isEmpty ? displayName : given) : "\(family) \(given)"
        return key.trimmingCharacters(in: .whitespaces).lowercased()
    }

    var photoURL: URL? {
        guard let photo = photos?.first(where: { $0.isDefault != true }), let s = photo.url else { return nil }
        return URL(string: s)
    }

    var groupResourceNames: [String] {
        (memberships ?? []).compactMap { $0.contactGroupMembership?.contactGroupResourceName }
    }

    var isStarred: Bool { groupResourceNames.contains("contactGroups/starred") }
}

/// The fields GNative writes when creating or updating a contact.
struct GPersonWrite: Encodable {
    var etag: String?
    var names: [GPersonName]?
    var emailAddresses: [GPersonEmail]?
    var phoneNumbers: [GPersonPhone]?
    var addresses: [GPersonAddress]?
    var organizations: [GPersonOrganization]?
    var birthdays: [GPersonBirthday]?
    var biographies: [GPersonBiography]?
    var urls: [GPersonURL]?

    init(_ p: GPerson) {
        etag = p.etag
        names = p.names
        emailAddresses = p.emailAddresses
        phoneNumbers = p.phoneNumbers
        addresses = p.addresses
        organizations = p.organizations
        birthdays = p.birthdays
        biographies = p.biographies
        urls = p.urls
    }
}

struct GConnectionsResponse: Decodable {
    var connections: [GPerson]?
    var nextPageToken: String?
    var nextSyncToken: String?
}

struct GContactGroup: Codable, Hashable, Sendable {
    var resourceName: String
    var name: String?
    var formattedName: String?
    var groupType: String?
    var memberCount: Int?

    var title: String { formattedName ?? name ?? resourceName }
    var isUserGroup: Bool { groupType == "USER_CONTACT_GROUP" }
}

struct GContactGroupsResponse: Decodable {
    var contactGroups: [GContactGroup]?
    var nextPageToken: String?
}

// MARK: - API

/// Typed wrapper over the Google People API (contacts).
final class PeopleAPI: @unchecked Sendable {
    let client: GoogleClient
    private let base = "https://people.googleapis.com/v1/"

    static let personFields = "names,emailAddresses,phoneNumbers,addresses,organizations,birthdays,biographies,urls,photos,memberships,metadata"
    /// Fields the contact editor changes.
    static let editableFields = "names,emailAddresses,phoneNumbers,addresses,organizations,birthdays,biographies,urls"

    enum SyncError: Error { case expiredSyncToken }

    init(client: GoogleClient) { self.client = client }

    private func url(_ path: String, _ query: [URLQueryItem] = []) -> URL {
        var comps = URLComponents(string: base + path)!
        if !query.isEmpty { comps.queryItems = query }
        return comps.url!
    }

    /// All contacts, or the changes since `syncToken` (deleted ones carry metadata.deleted).
    func connections(syncToken: String?) async throws -> (people: [GPerson], syncToken: String?) {
        var out: [GPerson] = []
        var page: String?
        var nextSync: String?
        repeat {
            var q = [
                URLQueryItem(name: "personFields", value: Self.personFields),
                URLQueryItem(name: "pageSize", value: "1000"),
                URLQueryItem(name: "requestSyncToken", value: "true"),
            ]
            if let syncToken { q.append(URLQueryItem(name: "syncToken", value: syncToken)) }
            if let page { q.append(URLQueryItem(name: "pageToken", value: page)) }
            do {
                let resp: GConnectionsResponse = try await client.json("GET", url("people/me/connections", q))
                out += resp.connections ?? []
                page = resp.nextPageToken
                nextSync = resp.nextSyncToken ?? nextSync
            } catch APIError.http(let code, let body, _) where syncToken != nil && (code == 410 || body.contains("EXPIRED_SYNC_TOKEN")) {
                throw SyncError.expiredSyncToken
            }
        } while page != nil
        return (out, nextSync)
    }

    func contactGroups() async throws -> [GContactGroup] {
        var out: [GContactGroup] = []
        var page: String?
        repeat {
            var q = [URLQueryItem(name: "pageSize", value: "1000"), URLQueryItem(name: "groupFields", value: "name,groupType,memberCount")]
            if let page { q.append(URLQueryItem(name: "pageToken", value: page)) }
            let resp: GContactGroupsResponse = try await client.json("GET", url("contactGroups", q))
            out += resp.contactGroups ?? []
            page = resp.nextPageToken
        } while page != nil
        return out
    }

    func create(_ person: GPerson) async throws -> GPerson {
        try await client.json("POST", url("people:createContact", [URLQueryItem(name: "personFields", value: Self.personFields)]),
                              body: GPersonWrite(person))
    }

    func update(_ person: GPerson) async throws -> GPerson {
        try await client.json("PATCH", url("\(person.resourceName):updateContact", [
            URLQueryItem(name: "updatePersonFields", value: Self.editableFields),
            URLQueryItem(name: "personFields", value: Self.personFields),
        ]), body: GPersonWrite(person))
    }

    func delete(resourceName: String) async throws {
        let _: EmptyResponse = try await client.json("DELETE", url("\(resourceName):deleteContact"))
    }

    struct ModifyMembers: Encodable {
        var resourceNamesToAdd: [String]?
        var resourceNamesToRemove: [String]?
    }

    func modifyGroup(_ group: String, add: [String] = [], remove: [String] = []) async throws {
        let _: EmptyResponse = try await client.json("POST", url("\(group)/members:modify"),
                                                     body: ModifyMembers(resourceNamesToAdd: add.isEmpty ? nil : add,
                                                                         resourceNamesToRemove: remove.isEmpty ? nil : remove))
    }

    struct NewGroup: Encodable {
        struct Group: Encodable { var name: String }
        var contactGroup: Group
    }

    func createGroup(name: String) async throws -> GContactGroup {
        try await client.json("POST", url("contactGroups"), body: NewGroup(contactGroup: .init(name: name)))
    }
}
