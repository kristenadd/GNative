import Foundation

/// Identifies a mailbox. `accountID == nil` means a unified mailbox across all accounts.
struct MailboxRef: Hashable, Codable, Sendable {
    var accountID: String?
    var labelID: String

    static let unifiedInbox = MailboxRef(accountID: nil, labelID: "INBOX")

    var stringValue: String { "\(accountID ?? "*")#\(labelID)" }
    var isUnified: Bool { accountID == nil }
}

/// A node in the sidebar tree. Placeholder nodes (no label) exist for path
/// components like "Work" in "Work/Projects" when "Work" isn't itself a label.
struct MailboxNode: Identifiable, Hashable, Sendable {
    var id: String
    var ref: MailboxRef?
    var name: String
    var path: String
    var systemImage: String
    var unread: Int = 0
    var total: Int = 0
    var showsTotal = false
    var isSystem = false
    var color: String?
    var children: [MailboxNode] = []

    var isSelectable: Bool { ref != nil }
    var labelID: String? { ref?.labelID }
    var optionalChildren: [MailboxNode]? { children.isEmpty ? nil : children }

    /// Walks the subtree.
    func allNodes() -> [MailboxNode] { [self] + children.flatMap { $0.allNodes() } }
}

enum MailboxTreeBuilder {
    struct SystemBox {
        let labelID: String
        let name: String
        let image: String
        let aliases: [String]
        let showsTotal: Bool
    }

    static let systemBoxes: [SystemBox] = [
        .init(labelID: "INBOX", name: "Inbox", image: "tray", aliases: ["inbox"], showsTotal: false),
        .init(labelID: "STARRED", name: "Starred", image: "star", aliases: ["starred", "flagged"], showsTotal: false),
        .init(labelID: "IMPORTANT", name: "Important", image: "tag", aliases: ["important"], showsTotal: false),
        .init(labelID: "DRAFT", name: "Drafts", image: "doc", aliases: ["drafts", "draft"], showsTotal: true),
        .init(labelID: "SENT", name: "Sent", image: "paperplane", aliases: ["sent", "sent mail"], showsTotal: false),
        .init(labelID: MailboxID.allMail, name: "All Mail", image: "archivebox", aliases: ["all mail", "archive"], showsTotal: false),
        .init(labelID: "SPAM", name: "Junk", image: "xmark.bin", aliases: ["spam", "junk"], showsTotal: false),
        .init(labelID: "TRASH", name: "Trash", image: "trash", aliases: ["trash", "bin"], showsTotal: false),
    ]

    static func displayName(forLabelID id: String) -> String? {
        systemBoxes.first { $0.labelID == id }?.name
    }

    static func icon(forLabelID id: String) -> String {
        systemBoxes.first { $0.labelID == id }?.image ?? "folder"
    }

    /// Builds the system mailbox list (with nested children such as INBOX/Family)
    /// and the user label tree for one account.
    static func build(labels: [GLabel], accountID: String, hideImportant: Bool = true) -> (system: [MailboxNode], user: [MailboxNode]) {
        let byID = Dictionary(labels.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var systemRoots: [String: Node] = [:]
        var order: [String] = []
        for box in systemBoxes where !(hideImportant && box.labelID == "IMPORTANT") {
            let label = byID[box.labelID]
            let node = Node(name: box.name, path: box.name)
            node.labelID = box.labelID
            node.image = box.image
            node.isSystem = true
            node.showsTotal = box.showsTotal
            node.unread = label?.messagesUnread ?? 0
            node.total = label?.messagesTotal ?? 0
            systemRoots[box.labelID] = node
            order.append(box.labelID)
        }

        let userRoot = Node(name: "", path: "")
        let userLabels = labels.filter { !$0.isSystem }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        for label in userLabels {
            let comps = label.name.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard !comps.isEmpty else { continue }
            var parent = userRoot
            var rest = comps
            if comps.count > 1,
               let box = systemBoxes.first(where: { $0.aliases.contains(comps[0].lowercased()) }),
               let root = systemRoots[box.labelID] {
                parent = root
                rest = Array(comps.dropFirst())
            }
            var pathSoFar = parent === userRoot ? "" : comps[0]
            for (i, comp) in rest.enumerated() {
                pathSoFar = pathSoFar.isEmpty ? comp : pathSoFar + "/" + comp
                let child = parent.child(named: comp, path: pathSoFar)
                if i == rest.count - 1 {
                    child.labelID = label.id
                    child.unread = label.messagesUnread ?? 0
                    child.total = label.messagesTotal ?? 0
                    child.color = label.color?.backgroundColor
                }
                parent = child
            }
        }

        let system = order.compactMap { systemRoots[$0]?.freeze(accountID: accountID) }
        let user = userRoot.sortedChildren.map { $0.freeze(accountID: accountID) }
        return (system, user)
    }

    /// Full Gmail label name for a new child of `parentPath` (e.g. "INBOX/Family").
    static func labelName(parentPath: String?, name: String) -> String {
        guard let parentPath, !parentPath.isEmpty else { return name }
        return "\(parentPath)/\(name)"
    }

    private final class Node {
        var name: String
        var path: String
        var labelID: String?
        var image = "folder"
        var unread = 0
        var total = 0
        var isSystem = false
        var showsTotal = false
        var color: String?
        var children: [String: Node] = [:]

        init(name: String, path: String) {
            self.name = name
            self.path = path
        }

        func child(named name: String, path: String) -> Node {
            if let c = children[name.lowercased()] { return c }
            let c = Node(name: name, path: path)
            children[name.lowercased()] = c
            return c
        }

        var sortedChildren: [Node] {
            children.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }

        func freeze(accountID: String) -> MailboxNode {
            let ref = labelID.map { MailboxRef(accountID: accountID, labelID: $0) }
            return MailboxNode(
                id: "\(accountID)#\(labelID ?? "path:" + path)",
                ref: ref,
                name: name,
                path: path,
                systemImage: image,
                unread: unread,
                total: total,
                showsTotal: showsTotal,
                isSystem: isSystem,
                color: color,
                children: sortedChildren.map { $0.freeze(accountID: accountID) }
            )
        }
    }
}

/// Computes label changes for moving messages between mailboxes, like Mail's drag & drop.
enum MoveRules {
    struct Change: Equatable {
        var add: [String]
        var remove: [String]
    }

    /// Mailboxes that behave like folders (a message "lives" in them).
    static func isFolderLike(_ label: String) -> Bool {
        !["STARRED", "IMPORTANT", "SENT", "DRAFT", "UNREAD", MailboxID.allMail].contains(label)
    }

    static func canDrop(into target: String) -> Bool {
        !["SENT", "DRAFT", "UNREAD"].contains(target)
    }

    /// - Parameters:
    ///   - source: the mailbox the messages were dragged from (nil if unknown).
    ///   - target: the destination mailbox.
    ///   - copy: Option-drag — add the label without removing the source.
    static func change(from source: String?, to target: String, copy: Bool = false) -> Change? {
        guard canDrop(into: target), source != target else { return nil }
        var add: [String] = []
        var remove: [String] = []

        switch target {
        case MailboxID.allMail:
            // Archive: remove the source folder label.
            if let s = source, isFolderLike(s) { remove.append(s) } else { remove.append("INBOX") }
            if source == "TRASH" || source == "SPAM" { remove = [source!] }
        case "TRASH":
            add.append("TRASH")
        case "SPAM":
            add.append("SPAM")
            remove.append("INBOX")
        case "STARRED", "IMPORTANT":
            add.append(target)
            return Change(add: add, remove: [])
        default:
            add.append(target)
        }

        if !copy, let s = source, s != target, isFolderLike(s), target != MailboxID.allMail, !remove.contains(s) {
            remove.append(s)
        }
        if target != "TRASH", target != "SPAM" {
            if source == "TRASH", !remove.contains("TRASH") { remove.append("TRASH") }
            if source == "SPAM", !remove.contains("SPAM") { remove.append("SPAM") }
        }
        if target == "TRASH" || target == "SPAM" {
            // Trash/Spam keep other labels in Gmail; only drop the source folder.
            remove.removeAll { $0 == "TRASH" || $0 == "SPAM" }
        }
        return Change(add: add, remove: remove)
    }
}
