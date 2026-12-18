import SwiftUI

/// Explains why Calendar or Contacts can't reach an account, with the fix as a button.
struct AccessBanner: View {
    @Environment(MailModel.self) private var mail
    let problems: [AccessProblem]
    var retry: () -> Void

    var body: some View {
        if !problems.isEmpty {
            VStack(spacing: 0) {
                ForEach(problems) { problem in
                    HStack(spacing: 10) {
                        Image(systemName: icon(problem.kind))
                            .foregroundStyle(.orange)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(problem.message).font(.callout.weight(.medium))
                                .lineLimit(2)
                                .help(problem.message)
                            Text(explanation(problem)).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        actions(problem)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    Divider()
                }
            }
            .background(Color.orange.opacity(0.08))
        }
    }

    private func icon(_ kind: AccessProblem.Kind) -> String {
        switch kind {
        case .needsPermission: "lock.shield"
        case .apiDisabled: "power"
        case .signedOut: "person.crop.circle.badge.exclamationmark"
        case .other: "exclamationmark.triangle"
        }
    }

    private func explanation(_ problem: AccessProblem) -> String {
        switch problem.kind {
        case .needsPermission:
            "\(problem.account) signed in before GNative asked for this. Sign in again and allow access when Google asks."
        case .apiDisabled:
            "Turn it on in Google Cloud Console for the project your GNative OAuth client is in, then try again."
        case .signedOut:
            "\(problem.account) needs to sign in again."
        case .other:
            problem.account
        }
    }

    @ViewBuilder
    private func actions(_ problem: AccessProblem) -> some View {
        switch problem.kind {
        case .needsPermission, .signedOut:
            Button("Allow Access…") { signIn(problem.account) }
                .disabled(mail.isSigningIn)
        case .apiDisabled(let url):
            if let url { Link("Turn On API", destination: url) }
            Button("Try Again", action: retry)
        case .other:
            Button("Try Again", action: retry)
        }
    }

    private func signIn(_ email: String) {
        guard let account = mail.account(email) else { return }
        Task {
            await mail.reauthenticate(account)
            retry()
        }
    }
}
