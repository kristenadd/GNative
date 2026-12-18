import Foundation

extension Error {
    /// True for task cancellation and cancelled URL requests, which aren't failures to report.
    var isCancellation: Bool {
        if self is CancellationError { return true }
        if let url = self as? URLError, url.code == .cancelled { return true }
        let ns = self as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }
}

enum APIError: LocalizedError {
    case http(Int, String, request: String = "")
    case invalidResponse

    var status: Int? { if case .http(let code, _, _) = self { return code }; return nil }

    /// Google's per-user rate limit (429, or 403 with a quota reason).
    var isRateLimit: Bool {
        guard case .http(let code, let body, _) = self else { return false }
        return Self.isRateLimit(status: code, body: body)
    }

    static func isRateLimit(status: Int, body: String) -> Bool {
        if status == 429 { return true }
        guard status == 403 else { return false }
        let b = body.lowercased()
        return b.contains("ratelimitexceeded") || b.contains("quota exceeded") || b.contains("rate_limit_exceeded")
    }

    var errorDescription: String? {
        switch self {
        case .http(let code, let body, let request) where Self.isRateLimit(status: code, body: body):
            return "Gmail is limiting how fast GNative can make changes right now. Wait a minute and try again. (\(code), \(request))"
        case .http(let code, let body, let request):
            let suffix = request.isEmpty ? "" : " (\(request))"
            if let data = body.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
                return "Google API error \(code): \(msg)\(suffix)"
            }
            return "Google API error \(code)\(suffix)"
        case .invalidResponse: return "Invalid response from Google"
        }
    }
}

/// Authenticated HTTP transport with retry/backoff, shared by Gmail and Pub/Sub.
final class GoogleClient: @unchecked Sendable {
    let auth: GoogleAuth
    let session: URLSession
    let meter: QuotaMeter
    /// When Google rate-limits this account, every request waits until this time, not just the one
    /// that was refused, so the app doesn't keep spending quota while it's exhausted.
    private let gate = RateGate()

    init(auth: GoogleAuth, accountLabel: String = "account") {
        self.auth = auth
        meter = QuotaMeter(account: accountLabel)
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForRequest = 60
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        session = URLSession(configuration: config)
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        return e
    }()

    func data(_ request: URLRequest, retries: Int = 4, quotaUnits: Int? = nil, quotaLabel: String? = nil) async throws -> (Data, HTTPURLResponse) {
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        let units = quotaUnits ?? GmailQuota.units(method: method, path: path)
        let label = quotaLabel ?? GmailQuota.endpoint(method: method, path: path)
        var attempt = 0
        var forcedRefresh = false
        while true {
            var req = request
            await gate.wait(units: units)
            await meter.record(units, what: attempt == 0 ? label : "\(label) (retry \(attempt))", priority: "-")
            let token = try await auth.validAccessToken(forceRefresh: forcedRefresh && attempt > 0)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
            let (data, response): (Data, URLResponse)
            do {
                (data, response) = try await session.data(for: req)
            } catch let e as URLError where [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains(e.code) && attempt < retries {
                GmailQuota.log.notice("Network error \(e.code.rawValue, privacy: .public) on \(label, privacy: .public); retrying")
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt)) * 250_000_000))
                continue
            }
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            let rateLimited = APIError.isRateLimit(status: http.statusCode, body: String(decoding: data, as: UTF8.self))
            if !(200..<300).contains(http.statusCode) {
                GmailQuota.log.notice("HTTP \(http.statusCode, privacy: .public) from \(label, privacy: .public)\(rateLimited ? " (rate limit)" : "", privacy: .public)")
            }
            switch http.statusCode {
            case 200..<300:
                return (data, http)
            case 401 where !forcedRefresh:
                forcedRefresh = true
                attempt += 1
                continue
            case _ where rateLimited:
                // Gmail's quota is per minute: back off 4, 8, 16, 32, 60 s, pausing all requests.
                if attempt < max(retries, 5) {
                    attempt += 1
                    let delay = min(pow(2.0, Double(attempt + 1)), 60) + Double.random(in: 0...1)
                    GmailQuota.log.notice("Rate limited (\(http.statusCode, privacy: .public)) on \(label, privacy: .public); pausing requests \(Int(delay)) s")
                    await gate.pause(for: delay)
                    continue
                }
                throw APIError.http(http.statusCode, String(decoding: data, as: UTF8.self), request: Self.describe(req))
            case 500, 502, 503, 504:
                if attempt < retries {
                    attempt += 1
                    let jitter = Double.random(in: 0...0.3)
                    try await Task.sleep(nanoseconds: UInt64((pow(2.0, Double(attempt)) * 0.5 + jitter) * 1_000_000_000))
                    continue
                }
                throw APIError.http(http.statusCode, String(decoding: data, as: UTF8.self), request: Self.describe(req))
            default:
                throw APIError.http(http.statusCode, String(decoding: data, as: UTF8.self), request: Self.describe(req))
            }
        }
    }

    /// "POST pubsub.googleapis.com/v1/projects/p/topics/t:getIamPolicy", without the query string.
    static func describe(_ req: URLRequest) -> String {
        guard let url = req.url else { return "" }
        return "\(req.httpMethod ?? "GET") \(url.host ?? "")\(url.path)"
    }

    func json<T: Decodable>(_ method: String, _ url: URL, body: (any Encodable)? = nil, as: T.Type = T.self, timeout: TimeInterval? = nil) async throws -> T {
        var req = URLRequest(url: url)
        req.httpMethod = method
        if let timeout { req.timeoutInterval = timeout }
        if let body {
            req.httpBody = try Self.encoder.encode(body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, _) = try await self.data(req)
        if T.self == EmptyResponse.self, data.isEmpty || data.allSatisfy({ $0 == 0x20 || $0 == 0x0A }) {
            return EmptyResponse() as! T
        }
        return try JSONDecoder().decode(T.self, from: data.isEmpty ? Data("{}".utf8) : data)
    }
}

/// Holds requests back while Google's rate limit is in effect.
/// Paces one account's Gmail requests. Besides the 15,000 units per minute limit, Gmail
/// throttles short bursts (roughly 250 units per second), so requests are spaced to an
/// average of `unitsPerSecond` with room for a `burst`. `pause(for:)` holds everything
/// while backing off from a rate-limit response.
actor RateGate {
    static let unitsPerSecond = 100.0
    static let burst = 150.0

    private var until = Date.distantPast
    /// Theoretical arrival time of the next request (generic cell rate algorithm).
    private var nextFree = Date.distantPast

    func pause(for seconds: Double) {
        until = max(until, Date().addingTimeInterval(seconds))
    }

    func wait(units: Int = 0) async {
        if units > 0 {
            let start = Self.reserve(units: units, now: Date(), nextFree: &nextFree)
            await sleep(until: start)
        }
        while true {
            let remaining = until.timeIntervalSinceNow
            guard remaining > 0 else { return }
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
        }
    }

    /// Books `units` and returns when they may be sent.
    static func reserve(units: Int, now: Date, nextFree: inout Date) -> Date {
        let after = max(nextFree, now).addingTimeInterval(Double(units) / unitsPerSecond)
        nextFree = after
        return max(now, after.addingTimeInterval(-burst / unitsPerSecond))
    }

    private func sleep(until date: Date) async {
        let delay = date.timeIntervalSinceNow
        guard delay > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
    }
}

// MARK: - Batch (multipart/mixed)

struct BatchItem: Sendable {
    var id: String
    var method: String = "GET"
    var path: String // e.g. /gmail/v1/users/me/messages/abc?format=metadata
    var jsonBody: Data?
}

struct BatchResult: Sendable {
    var id: String
    var status: Int
    var body: Data
}

enum BatchCodec {
    static func encode(_ items: [BatchItem], boundary: String) -> Data {
        var s = ""
        for item in items {
            s += "--\(boundary)\r\n"
            s += "Content-Type: application/http\r\n"
            s += "Content-ID: <item-\(item.id)>\r\n\r\n"
            s += "\(item.method) \(item.path)\r\n"
            if let body = item.jsonBody {
                s += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n\r\n"
                s += String(decoding: body, as: UTF8.self)
            }
            s += "\r\n"
        }
        s += "--\(boundary)--\r\n"
        return Data(s.utf8)
    }

    static func decode(_ data: Data, boundary: String) -> [BatchResult] {
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        var results: [BatchResult] = []
        for rawPart in text.components(separatedBy: "--\(boundary)") {
            let part = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
            if part.isEmpty || part == "--" { continue }
            guard let split = part.range(of: "\n\n") else { continue }
            let outer = part[..<split.lowerBound]
            let inner = part[split.upperBound...]
            var id = ""
            for line in outer.split(separator: "\n") where line.lowercased().hasPrefix("content-id:") {
                id = line.dropFirst("content-id:".count).trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
                if id.hasPrefix("response-") { id.removeFirst("response-".count) }
                if id.hasPrefix("item-") { id.removeFirst("item-".count) }
            }
            let statusLine = inner.split(separator: "\n").first ?? ""
            let status = Int(statusLine.split(separator: " ").dropFirst().first ?? "") ?? 0
            var body = Data()
            if let bodySplit = inner.range(of: "\n\n") {
                body = Data(inner[bodySplit.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).utf8)
            }
            results.append(BatchResult(id: id, status: status, body: body))
        }
        return results
    }
}

extension GoogleClient {
    /// Sends up to 100 sub-requests in one HTTP round-trip. Sub-requests that are
    /// rate limited are retried with backoff.
    func batch(_ items: [BatchItem], endpoint: URL = URL(string: "https://gmail.googleapis.com/batch/gmail/v1")!) async throws -> [String: BatchResult] {
        var pending = items
        var out: [String: BatchResult] = [:]
        var attempt = 0
        while !pending.isEmpty {
            let boundary = "batch_\(UUID().uuidString)"
            var req = URLRequest(url: endpoint)
            req.httpMethod = "POST"
            req.setValue("multipart/mixed; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.httpBody = BatchCodec.encode(pending, boundary: boundary)
            let batchUnits = pending.reduce(0) { $0 + GmailQuota.units(method: $1.method, path: $1.path) }
            let kinds = Set(pending.map { GmailQuota.endpoint(method: $0.method, path: $0.path) }).sorted().joined(separator: ", ")
            let (data, http) = try await self.data(req, quotaUnits: batchUnits, quotaLabel: "batch[\(pending.count)] \(kinds)")
            let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
            guard let respBoundary = MIMEHeader.parameter("boundary", in: contentType) else { throw APIError.invalidResponse }
            var retry: [BatchItem] = []
            let byID = Dictionary(uniqueKeysWithValues: pending.map { ($0.id, $0) })
            for r in BatchCodec.decode(data, boundary: respBoundary) {
                if (r.status >= 500 || APIError.isRateLimit(status: r.status, body: String(decoding: r.body, as: UTF8.self))),
                   attempt < 5, let item = byID[r.id] {
                    retry.append(item)
                } else {
                    out[r.id] = r
                }
            }
            pending = retry
            if !pending.isEmpty {
                attempt += 1
                // Sub-requests refused for running too many at once: retry just those, after a pause.
                try await Task.sleep(nanoseconds: UInt64(min(pow(2.0, Double(attempt)), 30) * 1_000_000_000))
            }
        }
        return out
    }
}
