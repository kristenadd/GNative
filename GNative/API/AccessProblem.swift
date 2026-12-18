import Foundation
import os

/// Why a Google API call for one account can't work yet, in terms the app can act on.
struct AccessProblem: Equatable, Identifiable {
    enum Kind: Equatable {
        /// The account signed in before GNative asked for this permission.
        case needsPermission
        /// The API isn't turned on in the Google Cloud project; `enableURL` opens its page.
        case apiDisabled(enableURL: URL?)
        case signedOut
        case other
    }

    var account: String
    var kind: Kind
    var message: String

    var id: String { account }

    static let log = Logger(subsystem: "com.gnative.mail", category: "access")

    /// Classifies an error from a Calendar or People API call.
    static func from(_ error: Error, account: String, service: String, apiID: String) -> AccessProblem {
        let problem = classify(error, account: account, service: service, apiID: apiID)
        log.error("\(service, privacy: .public) unavailable (\(String(describing: problem.kind), privacy: .public)): \(String(error.localizedDescription.prefix(500)), privacy: .public)")
        return problem
    }

    private static func classify(_ error: Error, account: String, service: String, apiID: String) -> AccessProblem {
        if case AuthError.notSignedIn = error {
            return AccessProblem(account: account, kind: .signedOut, message: "Sign in again to continue.")
        }
        if case APIError.http(let code, let body, _) = error, code == 403 || code == 401 {
            let lower = body.lowercased()
            if lower.contains("access_token_scope_insufficient") || lower.contains("insufficient authentication scopes")
                || lower.contains("insufficientpermissions") {
                return AccessProblem(account: account, kind: .needsPermission,
                                     message: "GNative needs permission to use \(service).")
            }
            if lower.contains("service_disabled") || lower.contains("has not been used in project")
                || lower.contains("accessnotconfigured") || lower.contains("it is disabled") {
                return AccessProblem(account: account, kind: .apiDisabled(enableURL: enableURL(in: body, apiID: apiID)),
                                     message: "The \(service) API is turned off in your Google Cloud project.")
            }
        }
        return AccessProblem(account: account, kind: .other, message: error.localizedDescription)
    }

    /// Google's error names the console page that enables the API; fall back to its library page.
    static func enableURL(in body: String, apiID: String) -> URL? {
        if let range = body.range(of: #"https://console\.developers\.google\.com/apis/api/[^\s"\\]+"#, options: .regularExpression) {
            return URL(string: String(body[range]))
        }
        return URL(string: "https://console.cloud.google.com/apis/library/\(apiID)")
    }
}
