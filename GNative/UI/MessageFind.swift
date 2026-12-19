import AppKit
import SwiftUI
import WebKit

/// Find in a message's body (⌘F): highlights every match and steps through them.
/// Runs in its own script world, so it works although the message's own scripts are off.
@MainActor @Observable
final class MessageFind {
    var isVisible = false
    var query = ""
    var count = 0
    /// Index of the highlighted match, 0-based.
    var current = 0
    /// Bumped to move keyboard focus into the find field.
    var focusRequest = 0
    @ObservationIgnored weak var webView: WKWebView?

    func show() {
        isVisible = true
        focusRequest += 1
    }

    func hide() {
        isVisible = false
        count = 0
        Task { _ = await run("__gnClear()") }
        if let webView { webView.window?.makeFirstResponder(webView) }
    }

    func search() async {
        let found = await run("__gnFind(\(Self.jsString(query)))") as? Int ?? 0
        count = found
        current = 0
        if found > 0 { _ = await run("__gnFocus(0)") }
    }

    func next() { step(1) }
    func previous() { step(-1) }

    private func step(_ by: Int) {
        if !isVisible { show() }
        guard count > 0 else { return }
        current = (current + by + count) % count
        let index = current
        Task { _ = await run("__gnFocus(\(index))") }
    }

    /// ⌘E: search for the selected text.
    func useSelection() async {
        guard let text = await run("window.getSelection().toString()") as? String else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        query = String(trimmed.prefix(200))
        show()
        await search()
    }

    /// A new page lost the highlights; find again.
    func pageLoaded() {
        guard isVisible, !query.isEmpty else { return }
        Task { await search() }
    }

    @discardableResult
    private func run(_ call: String) async -> Any? {
        guard let webView else { return nil }
        return try? await webView.evaluateJavaScript(Self.library + call, in: nil, contentWorld: .defaultClient)
    }

    private static func jsString(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data("[\"\"]".utf8)
        return String(decoding: data, as: UTF8.self) + "[0]"
    }

    /// Wraps matches in <mark class="gn-find">; styles are in HTMLView.document.
    private static let library = """
    (function () {
      if (window.__gnFind) return;
      const state = { marks: [] };
      function clear() {
        for (const m of document.querySelectorAll('mark.gn-find')) {
          const parent = m.parentNode;
          parent.replaceChild(document.createTextNode(m.textContent), m);
          parent.normalize();
        }
        state.marks = [];
      }
      function find(q) {
        clear();
        if (!q) return 0;
        const lq = q.toLocaleLowerCase();
        const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
          acceptNode(n) {
            const p = n.parentElement;
            if (!p || /^(SCRIPT|STYLE|TITLE|NOSCRIPT)$/.test(p.nodeName)) return NodeFilter.FILTER_REJECT;
            if (p.getClientRects().length === 0) return NodeFilter.FILTER_REJECT; // hidden preheaders
            return n.nodeValue.toLocaleLowerCase().includes(lq) ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP;
          }
        });
        const nodes = [];
        while (walker.nextNode()) nodes.push(walker.currentNode);
        for (const n of nodes) {
          const text = n.nodeValue, lower = text.toLocaleLowerCase();
          const frag = document.createDocumentFragment();
          let pos = 0, idx;
          while ((idx = lower.indexOf(lq, pos)) !== -1) {
            frag.appendChild(document.createTextNode(text.slice(pos, idx)));
            const m = document.createElement('mark');
            m.className = 'gn-find';
            m.textContent = text.slice(idx, idx + q.length);
            frag.appendChild(m);
            state.marks.push(m);
            pos = idx + q.length;
          }
          frag.appendChild(document.createTextNode(text.slice(pos)));
          n.parentNode.replaceChild(frag, n);
        }
        return state.marks.length;
      }
      function focus(i) {
        state.marks.forEach((m, j) => m.classList.toggle('gn-cur', j === i));
        const m = state.marks[i];
        if (m) m.scrollIntoView({ block: 'center', inline: 'nearest' });
      }
      window.__gnFind = find; window.__gnFocus = focus; window.__gnClear = clear;
    })();
    """
}

/// The find bar above a message's body, like Safari's.
struct FindBar: View {
    @Bindable var find: MessageFind
    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find in Message", text: $find.query)
                    .textFieldStyle(.plain)
                    .focused($fieldFocused)
                    .onSubmit { find.next() }
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.shift) else { return .ignored }
                        find.previous()
                        return .handled
                    }
                if !find.query.isEmpty {
                    Button { find.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Clear")
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3)))
            .frame(maxWidth: 280)

            Text(status)
                .font(.callout)
                .foregroundStyle(find.count == 0 && !find.query.isEmpty ? .red : .secondary)
                .monospacedDigit()

            ControlGroup {
                Button { find.previous() } label: { Image(systemName: "chevron.left") }
                    .help("Previous (⇧⌘G)")
                Button { find.next() } label: { Image(systemName: "chevron.right") }
                    .help("Next (⌘G)")
            }
            .controlGroupStyle(.navigation)
            .disabled(find.count == 0)
            .fixedSize()

            Spacer()
            Button("Done") { find.hide() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .onExitCommand { find.hide() }
        .onChange(of: find.query) { Task { await find.search() } }
        .onChange(of: find.focusRequest, initial: true) { fieldFocused = true }
    }

    private var status: String {
        if find.query.isEmpty { return "" }
        if find.count == 0 { return "Not found" }
        return "\(find.current + 1) of \(find.count)"
    }
}

struct MessageFindKey: FocusedValueKey {
    typealias Value = MessageFind
}

extension FocusedValues {
    var messageFind: MessageFind? {
        get { self[MessageFindKey.self] }
        set { self[MessageFindKey.self] = newValue }
    }
}

/// Edit ▸ Find. In a message it uses the find bar; elsewhere (composing) it asks the text view.
struct FindCommands: Commands {
    @FocusedValue(\.messageFind) private var find

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Divider()
            Menu("Find") {
                Button("Find…") { find != nil ? find!.show() : textFinder(.showFindInterface) }
                    .keyboardShortcut("f")
                Button("Find Next") { find != nil ? find!.next() : textFinder(.nextMatch) }
                    .keyboardShortcut("g")
                Button("Find Previous") { find != nil ? find!.previous() : textFinder(.previousMatch) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Use Selection for Find") {
                    if let find { Task { await find.useSelection() } } else { textFinder(.setSearchString) }
                }
                .keyboardShortcut("e")
            }
        }
    }

    private func textFinder(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        NSApp.sendAction(#selector(NSTextView.performFindPanelAction(_:)), to: nil, from: item)
    }
}
