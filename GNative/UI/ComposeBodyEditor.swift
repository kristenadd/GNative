import AppKit
import SwiftUI

/// Lets the compose window insert images into the body editor and focus it.
@MainActor
final class ComposeEditorController {
    fileprivate weak var textView: ComposeTextView?

    func focus() {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
    }

    /// Inserts images at a character index (from a drop), or at the insertion point.
    func insert(_ images: [InlineImage], at index: Int?) {
        guard let textView, let storage = textView.textStorage, !images.isEmpty else { return }
        let location = min(index ?? textView.selectedRange().location, storage.length)
        let ns = storage.string as NSString
        let piece = NSMutableAttributedString()
        if location > 0, ns.character(at: location - 1) != 0x0A {
            piece.append(NSAttributedString(string: "\n", attributes: ComposeTextView.textAttributes))
        }
        for image in images {
            piece.append(NSAttributedString(attachment: InlineImageAttachment(image: image, maxWidth: textView.imageMaxWidth)))
            piece.append(NSAttributedString(string: "\n", attributes: ComposeTextView.textAttributes))
        }
        let range = NSRange(location: location, length: 0)
        guard textView.shouldChangeText(in: range, replacementString: piece.string) else { return }
        storage.replaceCharacters(in: range, with: piece)
        textView.didChangeText()
        textView.setSelectedRange(NSRange(location: location + piece.length, length: 0))
        textView.window?.makeFirstResponder(textView)
    }
}

final class InlineImageAttachment: NSTextAttachment {
    /// The image itself travels with the attachment, so cut, paste and undo keep it.
    let inline: InlineImage

    init(image: InlineImage, maxWidth: CGFloat) {
        inline = image
        super.init(data: nil, ofType: nil)
        self.image = NSImage(data: image.data)
        let width = CGFloat(image.displayWidth)
        let height = CGFloat(image.displayHeight)
        let scale = min(1, maxWidth / max(width, 1))
        bounds = CGRect(x: 0, y: 0, width: width * scale, height: height * scale)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// Plain-text editor that can hold inline images and reports files dropped on it, with the
/// character index under the pointer.
final class ComposeTextView: NSTextView {
    static let textAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 13),
        .foregroundColor: NSColor.textColor,
    ]

    var onDropFiles: (([URL], Int) -> Void)?

    var imageMaxWidth: CGFloat {
        let width = (textContainer?.size.width ?? 0) - 2 * (textContainer?.lineFragmentPadding ?? 0)
        return width > 50 ? width : 480
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + [.fileURL]
    }

    private func fileURLs(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                            options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = super.draggingEntered(sender)
        return fileURLs(sender).isEmpty ? op : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = super.draggingUpdated(sender)
        return fileURLs(sender).isEmpty ? op : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = fileURLs(sender)
        guard !urls.isEmpty else { return super.performDragOperation(sender) }
        let index = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
        cleanUpAfterDragOperation()
        onDropFiles?(urls, index)
        return true
    }

    // The body is plain text plus images: pasted text drops its formatting.
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
}

/// The compose body: text with embedded images. `text` holds U+FFFC where each image sits,
/// and `images` lists them in order.
struct ComposeBodyEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var images: [InlineImage]
    let controller: ComposeEditorController
    var onDropFiles: ([URL], Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = ComposeTextView(usingTextLayoutManager: false)
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: 13)
        textView.typingAttributes = ComposeTextView.textAttributes
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = context.coordinator
        textView.onDropFiles = { urls, index in context.coordinator.parent.onDropFiles(urls, index) }
        textView.updateDragTypeRegistration()

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.documentView = textView
        controller.textView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? ComposeTextView else { return }
        controller.textView = textView
        if context.coordinator.lastText != text {
            textView.textStorage?.setAttributedString(Self.attributed(text, images: images, maxWidth: textView.imageMaxWidth))
            context.coordinator.lastText = text
        }
    }

    static func attributed(_ text: String, images: [InlineImage], maxWidth: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString()
        var remaining = images.makeIterator()
        let parts = text.components(separatedBy: ComposeDraft.imageMarker)
        for (index, part) in parts.enumerated() {
            result.append(NSAttributedString(string: part, attributes: ComposeTextView.textAttributes))
            if index < parts.count - 1, let image = remaining.next() {
                result.append(NSAttributedString(attachment: InlineImageAttachment(image: image, maxWidth: maxWidth)))
            }
        }
        return result
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposeBodyEditor
        var lastText: String?

        init(_ parent: ComposeBodyEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView, let storage = textView.textStorage else { return }
            var text = ""
            var images: [InlineImage] = []
            let string = storage.string as NSString
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                if let attachment = value as? InlineImageAttachment {
                    text += ComposeDraft.imageMarker
                    images.append(attachment.inline)
                } else {
                    text += string.substring(with: range).replacingOccurrences(of: ComposeDraft.imageMarker, with: "")
                }
            }
            lastText = text
            if parent.text != text { parent.text = text }
            if images.map(\.id) != parent.images.map(\.id) { parent.images = images }
        }
    }
}
