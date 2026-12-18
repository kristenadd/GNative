import AppKit
import CryptoKit
import Foundation

enum OAuthConfig {
    static let scopes = [
        "https://www.googleapis.com/auth/gmail.modify",
        "https://www.googleapis.com/auth/gmail.labels",
        "https://www.googleapis.com/auth/gmail.settings.basic",
        "https://www.googleapis.com/auth/pubsub",
        "https://www.googleapis.com/auth/calendar",
        "https://www.googleapis.com/auth/contacts",
        "email",
    ]

    private static func bundled(_ key: String) -> String {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    static var clientID: String {
        let v = UserDefaults.standard.string(forKey: "oauth.clientID") ?? ""
        return v.isEmpty ? bundled("GNativeOAuthClientID") : v
    }

    static var clientSecret: String {
        let v = UserDefaults.standard.string(forKey: "oauth.clientSecret") ?? ""
        return v.isEmpty ? bundled("GNativeOAuthClientSecret") : v
    }

    static var isConfigured: Bool { !clientID.isEmpty }

    static func save(clientID: String, clientSecret: String) {
        UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "oauth.clientID")
        UserDefaults.standard.set(clientSecret.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "oauth.clientSecret")
    }
}

enum AuthError: LocalizedError {
    case notConfigured
    case notSignedIn
    case denied(String)
    case tokenExchange(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: "No Google OAuth client is configured."
        case .notSignedIn: "You are not signed in."
        case .denied(let s): "Sign-in was cancelled: \(s)"
        case .tokenExchange(let s): "Could not complete sign-in: \(s)"
        }
    }
}

private struct TokenResponse: Decodable {
    var access_token: String
    var expires_in: Double?
    var refresh_token: String?
    var scope: String?
}

/// Owns OAuth tokens. The refresh token lives in the Keychain; access tokens live in memory.
actor GoogleAuth {
    private var accessToken: String?
    private var expiry = Date.distantPast
    /// The token refresh in flight, shared by every caller that needs a token meanwhile.
    private var refreshTask: Task<(token: String, lifetime: Double), Error>?
    private var refreshToken: String?
    private var loadedFromKeychain = false

    /// Keychain account under which this account's refresh token is stored.
    private var refreshAccount: String

    /// - Parameter accountEmail: the Gmail address; `nil` for an account that is still signing in.
    init(accountEmail: String?) {
        refreshAccount = accountEmail.map { "refresh_token:\($0.lowercased())" } ?? "refresh_token:pending-\(UUID().uuidString)"
    }

    /// After interactive sign-in we learn the email; move the token to its permanent key.
    func bind(toEmail email: String) {
        let newKey = "refresh_token:\(email.lowercased())"
        guard newKey != refreshAccount else { return }
        if let token = refreshToken { Keychain.set(token, for: newKey) }
        Keychain.delete(refreshAccount)
        refreshAccount = newKey
    }

    private func loadRefreshToken() -> String? {
        if !loadedFromKeychain {
            refreshToken = Keychain.get(refreshAccount)
            loadedFromKeychain = true
        }
        return refreshToken
    }

    var isSignedIn: Bool { loadRefreshToken() != nil }

    func signOut() {
        if let token = refreshToken ?? Keychain.get(refreshAccount) {
            var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = Self.formEncode(["token": token])
            URLSession.shared.dataTask(with: req).resume()
        }
        Keychain.delete(refreshAccount)
        refreshToken = nil
        accessToken = nil
        expiry = .distantPast
    }

    /// Interactive sign-in via the system browser and a loopback redirect.
    func signIn() async throws {
        guard OAuthConfig.isConfigured else { throw AuthError.notConfigured }
        let server = try LoopbackServer()
        let port = try await server.start()
        let redirectURI = "http://127.0.0.1:\(port)"
        let verifier = Self.randomURLSafe(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncodedString()
        let state = Self.randomURLSafe(24)

        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            .init(name: "client_id", value: OAuthConfig.clientID),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: OAuthConfig.scopes.joined(separator: " ")),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
            .init(name: "access_type", value: "offline"),
            .init(name: "include_granted_scopes", value: "true"),
            .init(name: "prompt", value: "consent select_account"),
        ]
        let url = comps.url!
        await MainActor.run { _ = NSWorkspace.shared.open(url) }

        let callback = try await server.waitForRedirect()
        let items = Dictionary(uniqueKeysWithValues: (callback.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        if let err = items["error"] { throw AuthError.denied(err) }
        guard items["state"] == state, let code = items["code"] else {
            throw AuthError.tokenExchange("State mismatch")
        }

        var params = [
            "code": code,
            "client_id": OAuthConfig.clientID,
            "redirect_uri": redirectURI,
            "grant_type": "authorization_code",
            "code_verifier": verifier,
        ]
        if !OAuthConfig.clientSecret.isEmpty { params["client_secret"] = OAuthConfig.clientSecret }
        let token = try await Self.tokenRequest(params)
        guard let refresh = token.refresh_token else {
            throw AuthError.tokenExchange("Google did not return a refresh token")
        }
        Keychain.set(refresh, for: refreshAccount)
        refreshToken = refresh
        loadedFromKeychain = true
        accessToken = token.access_token
        expiry = Date().addingTimeInterval((token.expires_in ?? 3600) - 120)
    }

    func validAccessToken(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh, let token = accessToken, Date() < expiry { return token }
        if let task = refreshTask { return try await task.value.token }
        guard let refresh = loadRefreshToken() else { throw AuthError.notSignedIn }
        let task = Task<(token: String, lifetime: Double), Error> {
            var params = [
                "refresh_token": refresh,
                "client_id": OAuthConfig.clientID,
                "grant_type": "refresh_token",
            ]
            if !OAuthConfig.clientSecret.isEmpty { params["client_secret"] = OAuthConfig.clientSecret }
            let token = try await Self.tokenRequest(params)
            return (token.access_token, token.expires_in ?? 3600)
        }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            let result = try await task.value
            accessToken = result.token
            expiry = Date().addingTimeInterval(result.lifetime - 120)
            return result.token
        } catch AuthError.tokenExchange(let message) where message.contains("invalid_grant") {
            Keychain.delete(refreshAccount)
            refreshToken = nil
            throw AuthError.notSignedIn
        }
    }

    private static func tokenRequest(_ params: [String: String]) async throws -> TokenResponse {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formEncode(params)
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw AuthError.tokenExchange(String(decoding: data, as: UTF8.self))
        }
        return try JSONDecoder().decode(TokenResponse.self, from: data)
    }

    private static func formEncode(_ params: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = params.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&")
        return Data(body.utf8)
    }

    private static func randomURLSafe(_ bytes: Int) -> String {
        var buffer = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &buffer)
        return Data(buffer).base64URLEncodedString()
    }
}
