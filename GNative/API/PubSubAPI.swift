import Foundation

/// Minimal Cloud Pub/Sub client used to receive Gmail push notifications on the
/// desktop via a pull subscription (desktop apps can't receive webhooks).
final class PubSubAPI: @unchecked Sendable {
    let client: GoogleClient
    private let base = URL(string: "https://pubsub.googleapis.com/v1/")!

    static let gmailPushServiceAccount = "serviceAccount:gmail-api-push@system.gserviceaccount.com"

    init(client: GoogleClient) { self.client = client }

    struct TopicBody: Encodable {}
    struct SubscriptionBody: Encodable {
        var topic: String
        var ackDeadlineSeconds = 30
        var messageRetentionDuration = "3600s"
        var expirationPolicy = ExpirationPolicy()
        struct ExpirationPolicy: Encodable { var ttl = "2678400s" }
    }

    struct Policy: Codable {
        var bindings: [Binding]?
        var etag: String?
        var version: Int?
        struct Binding: Codable {
            var role: String
            var members: [String]
        }
    }

    struct SetPolicyBody: Encodable { var policy: Policy }

    /// Creates the topic (if needed), grants Gmail publish rights, and creates the subscription.
    func ensureSetup(project: String, topic: String, subscription: String) async throws {
        let topicPath = "projects/\(project)/topics/\(topic)"
        let subPath = "projects/\(project)/subscriptions/\(subscription)"

        do {
            let _: EmptyResponse = try await client.json("PUT", base.appendingPathComponent(topicPath), body: TopicBody())
        } catch let e as APIError where e.status == 409 {}

        // getIamPolicy is a GET in Pub/Sub v1; POST returns 404.
        var policy: Policy = try await client.json("GET", URL(string: base.absoluteString + topicPath + ":getIamPolicy")!)
        var bindings = policy.bindings ?? []
        if let i = bindings.firstIndex(where: { $0.role == "roles/pubsub.publisher" }) {
            if !bindings[i].members.contains(Self.gmailPushServiceAccount) {
                bindings[i].members.append(Self.gmailPushServiceAccount)
            }
        } else {
            bindings.append(.init(role: "roles/pubsub.publisher", members: [Self.gmailPushServiceAccount]))
        }
        policy.bindings = bindings
        let _: Policy = try await client.json("POST", URL(string: base.absoluteString + topicPath + ":setIamPolicy")!, body: SetPolicyBody(policy: policy))

        do {
            let _: EmptyResponse = try await client.json("PUT", base.appendingPathComponent(subPath), body: SubscriptionBody(topic: topicPath))
        } catch let e as APIError where e.status == 409 {}
    }

    struct PullBody: Encodable { var maxMessages = 50 }
    struct PullResponse: Decodable {
        var receivedMessages: [Received]?
        struct Received: Decodable {
            var ackId: String
            var message: Message
        }
        struct Message: Decodable { var data: String? }
    }

    struct Notification: Decodable {
        var emailAddress: String
        var historyId: UInt64
    }

    struct AckBody: Encodable { var ackIds: [String] }

    /// Long-polls the subscription. Returns notifications (already acknowledged).
    func pull(project: String, subscription: String) async throws -> [Notification] {
        let path = "projects/\(project)/subscriptions/\(subscription)"
        let resp: PullResponse = try await client.json("POST", URL(string: base.absoluteString + path + ":pull")!,
                                                       body: PullBody(), timeout: 120)
        let received = resp.receivedMessages ?? []
        guard !received.isEmpty else { return [] }
        let _: EmptyResponse = try await client.json("POST", URL(string: base.absoluteString + path + ":acknowledge")!,
                                                     body: AckBody(ackIds: received.map(\.ackId)))
        return received.compactMap { r in
            guard let s = r.message.data, let d = Data(base64Encoded: s) ?? Data(base64URLEncoded: s) else { return nil }
            return try? JSONDecoder().decode(Notification.self, from: d)
        }
    }
}
