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

    var errorDescription: String? {
        switch self {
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

    init(auth: GoogleAuth) {
        self.auth = auth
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

    func data(_ request: URLRequest, retries: Int = 4) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        var forcedRefresh = false
        while true {
            var req = request
            let token = try await auth.validAccessToken(forceRefresh: forcedRefresh && attempt > 0)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
            let (data, response): (Data, URLResponse)
            do {
                (data, response) = try await session.data(for: req)
            } catch let e as URLError where [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains(e.code) && attempt < retries {
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt)) * 250_000_000))
                continue
            }
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            switch http.statusCode {
            case 200..<300:
                return (data, http)
            case 401 where !forcedRefresh:
                forcedRefresh = true
                attempt += 1
                continue
            case 429, 500, 502, 503, 504:
                if attempt < retries {
                    attempt += 1
                    let jitter = Double.random(in: 0...0.3)
                    try await Task.sleep(nanoseconds: UInt64((pow(2.0, Double(attempt)) * 0.5 + jitter) * 1_000_000_000))
                    continue
                }
                throw APIError.http(http.statusCode, String(decoding: data, as: UTF8.self), request: Self.describe(req))
            case 403 where String(decoding: data, as: UTF8.self).contains("rateLimitExceeded") && attempt < retries:
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt)) * 1_000_000_000))
                continue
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
            let (data, http) = try await self.data(req)
            let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
            guard let respBoundary = MIMEHeader.parameter("boundary", in: contentType) else { throw APIError.invalidResponse }
            var retry: [BatchItem] = []
            let byID = Dictionary(uniqueKeysWithValues: pending.map { ($0.id, $0) })
            for r in BatchCodec.decode(data, boundary: respBoundary) {
                if (r.status == 429 || r.status >= 500 || (r.status == 403 && String(decoding: r.body, as: UTF8.self).contains("rateLimit"))),
                   attempt < 5, let item = byID[r.id] {
                    retry.append(item)
                } else {
                    out[r.id] = r
                }
            }
            pending = retry
            if !pending.isEmpty {
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt)) * 400_000_000))
            }
        }
        return out
    }
}
