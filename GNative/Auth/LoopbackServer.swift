import Foundation
import Network

/// A one-shot HTTP server on 127.0.0.1 that captures the OAuth redirect
/// (RFC 8252 loopback flow for native apps).
final class LoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "gnative.oauth.loopback")
    private var redirectContinuation: CheckedContinuation<URLComponents, Error>?
    private var finished = false

    init() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using: params)
    }

    /// Starts listening and returns the bound port.
    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            var resumed = false
            listener.stateUpdateHandler = { [weak self] state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    cont.resume(returning: self?.listener.port?.rawValue ?? 0)
                case .failed(let error):
                    resumed = true
                    cont.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
            listener.start(queue: queue)
        }
    }

    func waitForRedirect(timeout: TimeInterval = 300) async throws -> URLComponents {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                self.redirectContinuation = cont
                self.queue.asyncAfter(deadline: .now() + timeout) {
                    self.finish(.failure(URLError(.timedOut)))
                }
            }
        }
    }

    func stop() {
        queue.async { self.finish(.failure(CancellationError())) }
    }

    private func finish(_ result: Result<URLComponents, Error>) {
        guard !finished, let cont = redirectContinuation else { return }
        finished = true
        redirectContinuation = nil
        listener.cancel()
        cont.resume(with: result)
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            let firstLine = request.split(separator: "\r\n").first.map(String.init) ?? ""
            let pathPart = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let comps = URLComponents(string: "http://127.0.0.1\(pathPart)")
            let isCallback = comps?.queryItems?.contains { $0.name == "code" || $0.name == "error" } ?? false

            let body = isCallback
                ? "<html><body style=\"font-family:-apple-system;text-align:center;padding-top:80px\"><h2>Signed in to GNative</h2><p>You can close this tab and return to the app.</p></body></html>"
                : "Not found"
            let response = "HTTP/1.1 \(isCallback ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            conn.send(content: Data(response.utf8), completion: .contentProcessed { _ in conn.cancel() })
            if isCallback, let comps { self.finish(.success(comps)) }
        }
    }
}
