import Foundation
import Observation

/// Gmail push via Cloud Pub/Sub. One pull subscription serves every account:
/// each account `watch`es the same topic and notifications are routed by email.
/// Falls back to periodic History polling whenever push is off or failing.
@MainActor @Observable
final class PushManager {
    struct Config: Codable, Equatable {
        var project = ""
        var topic = "gnative-gmail"
        var subscription = "gnative-gmail-desktop"
        var ownerAccount = ""
        var enabled = false

        var topicName: String { "projects/\(project)/topics/\(topic)" }
        var isComplete: Bool { !project.isEmpty && !topic.isEmpty && !subscription.isEmpty && !ownerAccount.isEmpty }
    }

    enum State: Equatable {
        case off
        case connecting
        case listening
        case failed(String)
    }

    var config: Config {
        didSet { save() }
    }
    var state: State = .off
    var lastNotification: Date?

    private var pullTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private weak var model: MailModel?
    /// Keeps App Nap from throttling the pull loop while no window is open.
    private var activity: NSObjectProtocol?

    init() {
        if let data = UserDefaults.standard.data(forKey: "push.config"),
           let c = try? JSONDecoder().decode(Config.self, from: data) {
            config = c
        } else {
            config = Config()
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(config) { UserDefaults.standard.set(data, forKey: "push.config") }
    }

    func attach(_ model: MailModel) {
        guard self.model == nil else { return }
        self.model = model
        startPolling()
        if config.enabled, config.isComplete { Task { await start() } }
    }

    var pollInterval: TimeInterval {
        let user = UserDefaults.standard.double(forKey: "pollInterval")
        let base = user > 0 ? user : 60
        return state == .listening ? max(base, 600) : base
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                let interval = self?.pollInterval ?? 60
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                await self.model?.syncAllIncremental()
            }
        }
    }

    /// Creates Pub/Sub resources (if needed), registers every account's watch, and starts listening.
    func enable() async {
        config.enabled = true
        await start(setup: true)
    }

    func disable() async {
        config.enabled = false
        pullTask?.cancel()
        pullTask = nil
        endActivity()
        state = .off
        for account in model?.accounts ?? [] { try? await account.api.stopWatch() }
    }

    func start(setup: Bool = false) async {
        guard let model, let owner = model.account(config.ownerAccount) else {
            state = .failed("Choose the Google account that owns the Cloud project.")
            return
        }
        state = .connecting
        do {
            if setup {
                try await owner.pubsub.ensureSetup(project: config.project, topic: config.topic, subscription: config.subscription)
            }
            try await renewWatches()
            state = .listening
            startPullLoop(owner: owner)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// Gmail watches expire after 7 days; renew at least daily.
    func renewWatches() async throws {
        guard let model else { return }
        for account in model.accounts {
            _ = try await account.api.watch(topicName: config.topicName)
        }
        UserDefaults.standard.set(Date(), forKey: "push.lastWatch")
    }

    func accountAdded(_ account: Account) async {
        guard config.enabled, config.isComplete else { return }
        _ = try? await account.api.watch(topicName: config.topicName)
    }

    private func beginActivity() {
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "Listening for new mail")
    }

    private func endActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func startPullLoop(owner: Account) {
        pullTask?.cancel()
        beginActivity()
        let project = config.project
        let subscription = config.subscription
        let pubsub = owner.pubsub
        pullTask = Task { [weak self] in
            var backoff: UInt64 = 2
            while !Task.isCancelled {
                do {
                    let notes = try await pubsub.pull(project: project, subscription: subscription)
                    backoff = 2
                    guard let self else { return }
                    if self.state != .listening { self.state = .listening }
                    if !notes.isEmpty {
                        self.lastNotification = Date()
                        let emails = Set(notes.map { $0.emailAddress.lowercased() })
                        for email in emails { await self.model?.syncIncremental(email: email) }
                    }
                    if let last = UserDefaults.standard.object(forKey: "push.lastWatch") as? Date,
                       Date().timeIntervalSince(last) > 86_400 {
                        try? await self.renewWatches()
                    }
                } catch {
                    // A replaced or stopped loop's request ends as "cancelled": that's not a failure.
                    if error.isCancellation || Task.isCancelled { return }
                    await MainActor.run { self?.state = .failed(error.localizedDescription) }
                    try? await Task.sleep(nanoseconds: backoff * 1_000_000_000)
                    backoff = min(backoff * 2, 120)
                }
            }
        }
    }
}
