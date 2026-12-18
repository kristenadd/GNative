import Foundation
import Observation

/// One signed-in Gmail account: its credentials, cache and sync engine.
@MainActor @Observable
final class Account: Identifiable {
    let id: String // email address
    let auth: GoogleAuth
    let client: GoogleClient
    let api: GmailAPI
    let pubsub: PubSubAPI
    let calendarAPI: CalendarAPI
    let peopleAPI: PeopleAPI
    let store: MailStore
    let engine: SyncEngine

    var labels: [GLabel] = []
    var systemTree: [MailboxNode] = []
    var userTree: [MailboxNode] = []
    var sendAs: [GSendAs] = []
    var isSyncing = false
    var lastError: String?
    var lastSync: Date?
    var needsReauth = false

    var email: String { id }

    var defaultSendAs: GSendAs? {
        sendAs.first { $0.isDefault == true } ?? sendAs.first { $0.isPrimary == true } ?? sendAs.first
    }

    var displayName: String {
        defaultSendAs?.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? email
    }

    init(email: String, auth: GoogleAuth? = nil, storePath: String? = nil, offline: Bool = false) throws {
        id = email
        self.auth = auth ?? GoogleAuth(accountEmail: email)
        client = GoogleClient(auth: self.auth, accountLabel: email)
        api = GmailAPI(client: client)
        pubsub = PubSubAPI(client: client)
        calendarAPI = CalendarAPI(client: client)
        peopleAPI = PeopleAPI(client: client)
        store = try MailStore(accountID: email, path: storePath)
        engine = SyncEngine(accountID: email, api: api, store: store, offline: offline)
    }

    func loadCachedLabels() async {
        labels = await store.labels()
        rebuildTree()
    }

    func rebuildTree() {
        let hideImportant = !UserDefaults.standard.bool(forKey: "showImportant")
        let built = MailboxTreeBuilder.build(labels: labels, accountID: id, hideImportant: hideImportant)
        systemTree = built.system
        userTree = built.user
    }

    func label(_ id: String) -> GLabel? { labels.first { $0.id == id } }

    func displayName(forLabel labelID: String) -> String {
        if let name = MailboxTreeBuilder.displayName(forLabelID: labelID) { return name }
        let full = label(labelID)?.name ?? labelID
        return full.split(separator: "/").last.map(String.init) ?? full
    }

    /// All selectable mailboxes in sidebar order, for "Move to" menus.
    var allMailboxes: [MailboxNode] {
        (systemTree + userTree).flatMap { $0.allNodes() }.filter(\.isSelectable)
    }

    var unreadInbox: Int { label("INBOX")?.messagesUnread ?? 0 }
}

/// Persisted list of account emails, in sidebar order.
enum AccountList {
    private static let key = "accounts"
    static func load() -> [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func save(_ emails: [String]) { UserDefaults.standard.set(emails, forKey: key) }
}
