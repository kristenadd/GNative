import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Sizes offered when embedding an image, like Mail's Image Size menu.
enum ImageSize: String, CaseIterable, Identifiable, Sendable {
    case small, medium, large, actual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        case .actual: "Actual Size"
        }
    }

    /// Longest side in pixels, or nil to keep the original size.
    var maxPixels: Int? {
        switch self {
        case .small: 320
        case .medium: 640
        case .large: 1280
        case .actual: nil
        }
    }
}

enum ImageResizer {
    static func isImage(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
    }

    /// Pixel size as displayed (EXIF orientation applied).
    static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? (h, w) : (w, h)
    }

    /// The image to embed at `size`. JPEG and PNG files that are already small enough are sent
    /// as they are, GIFs are kept (so animation survives) and only shown smaller, and anything
    /// else is scaled and re-encoded as PNG (if it was PNG) or JPEG.
    static func inlineImage(from data: Data, filename: String, size: ImageSize) -> InlineImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let (width, height) = pixelSize(of: data) else { return nil }
        let type = CGImageSourceGetType(source).map { $0 as String } ?? ""
        let longest = max(width, height)
        let target = size.maxPixels.map { min($0, longest) } ?? longest

        if type == UTType.gif.identifier {
            let scale = Double(target) / Double(longest)
            return InlineImage(filename: filename, mimeType: "image/gif", data: data,
                               pixelWidth: width, pixelHeight: height,
                               displayWidth: max(1, Int((Double(width) * scale).rounded())))
        }

        let keepsFormat = type == UTType.jpeg.identifier || type == UTType.png.identifier
        let hasOrientation = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyOrientation] as? Int ?? 1
        if keepsFormat && target == longest && hasOrientation == 1 {
            let mime = type == UTType.png.identifier ? "image/png" : "image/jpeg"
            return InlineImage(filename: filename, mimeType: mime, data: data,
                               pixelWidth: width, pixelHeight: height, displayWidth: width)
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: target,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let png = type == UTType.png.identifier
        let outType = png ? UTType.png : UTType.jpeg
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, outType.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, png ? nil : [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }

        let base = (filename as NSString).deletingPathExtension
        return InlineImage(filename: "\(base).\(png ? "png" : "jpg")",
                           mimeType: png ? "image/png" : "image/jpeg",
                           data: out as Data,
                           pixelWidth: image.width, pixelHeight: image.height, displayWidth: image.width)
    }
}
