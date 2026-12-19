import SwiftUI
import UniformTypeIdentifiers
import WebKit

extension UTType {
    static let gnativeMessages = UTType(exportedAs: "com.gnative.mail.messages")
    static let gnativeMailbox = UTType(exportedAs: "com.gnative.mail.mailbox")
}

/// Payload for dragging messages onto mailboxes.
struct MessageDragPayload: Codable, Transferable {
    var keys: [String]
    var source: MailboxRef?

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .gnativeMessages)
    }
}

/// Payload for dragging a folder onto another folder (re-nesting labels).
struct MailboxDragPayload: Codable, Transferable {
    var accountID: String
    var path: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .gnativeMailbox)
    }
}

enum MailDateFormat {
    private static let time: DateFormatter = {
        let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none; return f
    }()
    private static let weekday: DateFormatter = {
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("EEEE"); return f
    }()
    private static let short: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .none; return f
    }()

    /// Mail-style relative date for the message list.
    static func list(_ date: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return time.string(from: date) }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        if let days = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: now)).day, days < 7, days > 0 {
            return weekday.string(from: date)
        }
        return short.string(from: date)
    }

    static func full(_ date: Date) -> String {
        date.formatted(date: .long, time: .shortened)
    }
}

extension Color {
    /// Parses Gmail label colors like "#16a766".
    init?(hex: String?) {
        guard var s = hex?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    /// Stable color per sender, for avatars.
    static func avatar(for seed: String) -> Color {
        let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .indigo, .green, .brown, .cyan, .mint]
        var hash: UInt32 = 5381
        for b in seed.lowercased().utf8 { hash = (hash &* 33) &+ UInt32(b) }
        return palette[Int(hash % UInt32(palette.count))]
    }
}

struct AvatarView: View {
    let address: EmailAddress
    var size: CGFloat = 36

    var body: some View {
        Circle()
            .fill(Color.avatar(for: address.email).gradient)
            .frame(width: size, height: size)
            .overlay(
                Text(address.initials.isEmpty ? "?" : address.initials)
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(.white)
            )
    }
}

/// Renders email HTML with JavaScript disabled; links open in the default browser.
struct HTMLView: NSViewRepresentable {
    let html: String
    var allowRemoteContent: Bool
    var isPlainText = false
    /// ⌘F in this message.
    var find: MessageFind?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        view.allowsMagnification = true
        find?.webView = view
        context.coordinator.find = find
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let doc = Self.document(html, allowRemote: allowRemoteContent, plainText: isPlainText)
        guard context.coordinator.lastHTML != doc else { return }
        context.coordinator.lastHTML = doc
        view.loadHTMLString(doc, baseURL: nil)
    }

    static func document(_ html: String, allowRemote: Bool, plainText: Bool = false) -> String {
        // HTML mail is designed for a white page (as in Mail); plain text follows the system appearance.
        let scheme = plainText ? ":root { color-scheme: light dark; }" : "html { background: #fff; color: #000; color-scheme: light; }"
        let img = allowRemote ? "img-src * data: blob:; media-src *; font-src * data:;" : "img-src data:; font-src data:;"
        let csp = "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline' *; \(img) script-src 'none';\">"
        let style = """
        <style>
        \(scheme)
        html { -webkit-text-size-adjust: 100%; }
        body { font: -apple-system-body; font-size: 13px; margin: 18px 22px; word-wrap: break-word; }
        blockquote.gmail_quote, blockquote[type=cite] { color: #555; }
        pre.gnative-text { white-space: pre-wrap; font: inherit; margin: 0; }
        img { max-width: 100%; height: auto; }
        mark.gn-find { background: rgba(255, 221, 0, 0.55); color: inherit; border-radius: 2px; }
        mark.gn-find.gn-cur { background: #ff9f0a; color: #000; }
        </style>
        """
        return "<!DOCTYPE html><html><head><meta charset=\"utf-8\">\(csp)\(style)</head><body>\(html)</body></html>"
    }

    /// Wraps a plain-text body, linkifying URLs and dimming quoted lines.
    static func html(fromPlainText text: String) -> String {
        var escaped = HTMLEntities.escape(text)
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let ns = escaped as NSString
            var out = ""
            var last = 0
            for match in detector.matches(in: escaped, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
                let s = ns.substring(with: match.range)
                let href = match.url?.absoluteString ?? s
                out += "<a href=\"\(href)\">\(s)</a>"
                last = match.range.location + match.range.length
            }
            out += ns.substring(from: last)
            escaped = out
        }
        let lines = escaped.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            line.hasPrefix("&gt;") ? "<span style=\"color:#888\">\(line)</span>" : String(line)
        }
        return "<pre class=\"gnative-text\">\(lines.joined(separator: "\n"))</pre>"
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML: String?
        weak var find: MessageFind?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            MainActor.assumeIsolated { find?.pageLoaded() }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(url(action.request.url, isLocal: true) ? .allow : .cancel)
        }

        private func url(_ url: URL?, isLocal: Bool) -> Bool {
            guard let url else { return true }
            return url.scheme == "about" || url.scheme == "data" || url.absoluteString == "about:blank"
        }
    }
}

/// Byte count text for attachments.
func formatBytes(_ n: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
}
