import AppKit
import SwiftUI

/// Images dropped on a compose window, waiting for the embed-or-attach choice.
struct PendingImageDrop: Identifiable {
    struct Item: Identifiable {
        let id = UUID()
        let filename: String
        let data: Data
        let thumbnail: NSImage?
    }

    let id = UUID()
    let items: [Item]
    /// Where in the body the images were dropped; nil puts them at the insertion point.
    let index: Int?
}

/// Asks whether dropped images go in the message body (and at what size) or as attachments.
struct ImageDropSheet: View {
    enum Placement: Hashable { case embed, attach }

    let drop: PendingImageDrop
    var onEmbed: ([InlineImage]) -> Void
    var onAttach: ([OutgoingAttachment]) -> Void
    var onCancel: () -> Void

    @AppStorage("compose.imagePlacement") private var placementRaw = "embed"
    @AppStorage("compose.imageSize") private var size: ImageSize = .medium
    @State private var estimates: [ImageSize: String] = [:]

    private var placement: Binding<Placement> {
        Binding(get: { placementRaw == "attach" ? .attach : .embed },
                set: { placementRaw = $0 == .attach ? "attach" : "embed" })
    }

    private var count: Int { drop.items.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                ForEach(drop.items.prefix(4)) { item in
                    Group {
                        if let thumb = item.thumbnail {
                            Image(nsImage: thumb).resizable().scaledToFill()
                        } else {
                            Image(systemName: "photo").font(.largeTitle).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
                }
                if count > 4 {
                    Text("+\(count - 4)").foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(count == 1 ? drop.items[0].filename : "\(count) images")
                        .font(.headline).lineLimit(1)
                    Text(formatBytes(drop.items.reduce(0) { $0 + $1.data.count }))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.leading, 4)
            }

            Picker("", selection: placement) {
                Text("Embed in message").tag(Placement.embed)
                Text(count == 1 ? "Attach as file" : "Attach as files").tag(Placement.attach)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Image Size:").fixedSize()
                    Picker("Image Size:", selection: $size) {
                        ForEach(ImageSize.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                Text(estimates[size] ?? " ")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .padding(.leading, 2)
            }
            .disabled(placement.wrappedValue == .attach)
            .opacity(placement.wrappedValue == .attach ? 0.5 : 1)
            .padding(.leading, 20)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Button(placement.wrappedValue == .embed ? "Embed" : "Attach", action: finish)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .task { await estimate() }
    }

    private func finish() {
        switch placement.wrappedValue {
        case .attach:
            onAttach(drop.items.map {
                OutgoingAttachment(filename: $0.filename, mimeType: OutgoingAttachment.mimeType(forFilename: $0.filename), data: $0.data)
            })
        case .embed:
            onEmbed(drop.items.compactMap { ImageResizer.inlineImage(from: $0.data, filename: $0.filename, size: size) })
        }
    }

    /// "640 × 480 · 84 KB" for each size (the first image's dimensions, everyone's total bytes).
    private func estimate() async {
        let items = drop.items
        for option in ImageSize.allCases {
            let text = await Task.detached(priority: .userInitiated) { () -> String in
                let images = items.compactMap { ImageResizer.inlineImage(from: $0.data, filename: $0.filename, size: option) }
                guard let first = images.first else { return "" }
                let bytes = formatBytes(images.reduce(0) { $0 + $1.data.count })
                let dims = "\(first.displayWidth) × \(first.displayHeight)"
                return images.count == 1 ? "\(dims) · \(bytes)" : "\(dims) first image · \(bytes) total"
            }.value
            estimates[option] = text
        }
    }
}
