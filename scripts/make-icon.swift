#!/usr/bin/env swift
// Renders the GNative icon to every size the app, Google OAuth branding and the website need.
// Usage: swift scripts/make-icon.swift   (run from the repo root)
import AppKit

/// Draws the icon into a square of `size` points.
/// `inset` is the transparent margin macOS app icons use; 0 gives a full-bleed tile.
func drawIcon(size: CGFloat, inset: CGFloat, shadow: Bool) {
    let ctx = NSGraphicsContext.current!.cgContext
    let s = size / 1024 // design units are on a 1024 canvas
    let tile = CGRect(x: inset * s, y: inset * s, width: (1024 - 2 * inset) * s, height: (1024 - 2 * inset) * s)
    let radius = tile.width * 0.225
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: radius, yRadius: radius)

    // Tile with soft drop shadow.
    NSGraphicsContext.saveGraphicsState()
    if shadow {
        let sh = NSShadow()
        sh.shadowColor = NSColor.black.withAlphaComponent(0.28)
        sh.shadowBlurRadius = 28 * s
        sh.shadowOffset = NSSize(width: 0, height: -12 * s)
        sh.set()
    }
    NSColor.black.setFill()
    tilePath.fill()
    NSGraphicsContext.restoreGraphicsState()

    // Background gradient: sky blue to indigo.
    NSGraphicsContext.saveGraphicsState()
    tilePath.addClip()
    NSGradient(colors: [
        NSColor(srgbRed: 0.33, green: 0.62, blue: 1.00, alpha: 1),
        NSColor(srgbRed: 0.26, green: 0.36, blue: 0.95, alpha: 1),
        NSColor(srgbRed: 0.33, green: 0.22, blue: 0.82, alpha: 1),
    ])!.draw(in: tile, angle: -90)
    // Soft glow at the top.
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.28), NSColor.white.withAlphaComponent(0)])!
        .draw(in: CGRect(x: tile.minX, y: tile.midY, width: tile.width, height: tile.height / 2), angle: -90)
    NSGraphicsContext.restoreGraphicsState()

    // Envelope.
    func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: x * s, y: y * s, width: w * s, height: h * s)
    }
    let env = r(222, 290, 580, 410)
    let envPath = NSBezierPath(roundedRect: env, xRadius: 56 * s, yRadius: 56 * s)
    NSGraphicsContext.saveGraphicsState()
    let envShadow = NSShadow()
    envShadow.shadowColor = NSColor(srgbRed: 0.08, green: 0.06, blue: 0.35, alpha: 0.35)
    envShadow.shadowBlurRadius = 30 * s
    envShadow.shadowOffset = NSSize(width: 0, height: -14 * s)
    envShadow.set()
    NSColor.white.setFill()
    envPath.fill()
    NSGraphicsContext.restoreGraphicsState()

    // Subtle shading on the envelope body.
    NSGraphicsContext.saveGraphicsState()
    envPath.addClip()
    NSGradient(colors: [NSColor.white, NSColor(srgbRed: 0.90, green: 0.92, blue: 1.0, alpha: 1)])!.draw(in: env, angle: -90)

    // Flap: a "V" from the top corners down to the middle.
    let flap = NSBezierPath()
    flap.move(to: CGPoint(x: env.minX + 52 * s, y: env.maxY - 50 * s))
    flap.line(to: CGPoint(x: env.midX, y: env.minY + env.height * 0.40))
    flap.line(to: CGPoint(x: env.maxX - 52 * s, y: env.maxY - 50 * s))
    flap.lineWidth = 30 * s
    flap.lineCapStyle = .round
    flap.lineJoinStyle = .round
    NSColor(srgbRed: 0.36, green: 0.42, blue: 0.95, alpha: 1).setStroke()
    flap.stroke()
    NSGraphicsContext.restoreGraphicsState()

    // Badge: a bolt for push / speed.
    let badge = r(632, 560, 230, 230)
    NSGraphicsContext.saveGraphicsState()
    let badgeShadow = NSShadow()
    badgeShadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    badgeShadow.shadowBlurRadius = 18 * s
    badgeShadow.shadowOffset = NSSize(width: 0, height: -8 * s)
    badgeShadow.set()
    let circle = NSBezierPath(ovalIn: badge)
    NSGradient(colors: [
        NSColor(srgbRed: 1.00, green: 0.72, blue: 0.20, alpha: 1),
        NSColor(srgbRed: 0.98, green: 0.48, blue: 0.10, alpha: 1),
    ])!.draw(in: circle, angle: -90)
    NSGraphicsContext.restoreGraphicsState()
    NSColor.white.withAlphaComponent(0.9).setStroke()
    circle.lineWidth = 12 * s
    circle.stroke()

    let bx = badge.minX, by = badge.minY, bw = badge.width
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: bx + x * bw, y: by + y * bw) }
    let bolt = NSBezierPath()
    bolt.move(to: p(0.56, 0.86))
    bolt.line(to: p(0.30, 0.47))
    bolt.line(to: p(0.48, 0.47))
    bolt.line(to: p(0.42, 0.14))
    bolt.line(to: p(0.70, 0.55))
    bolt.line(to: p(0.52, 0.55))
    bolt.close()
    bolt.lineJoinStyle = .round
    NSColor.white.setFill()
    bolt.fill()
}

func render(pixels: Int, inset: CGFloat, shadow: Bool, to url: URL) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    drawIcon(size: CGFloat(pixels), inset: inset, shadow: shadow)
    NSGraphicsContext.restoreGraphicsState()
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = root.appendingPathComponent("GNative/Resources/Assets.xcassets/AppIcon.appiconset")

// macOS app icon: 824pt tile inside a 1024 canvas, per Apple's grid.
var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = points * scale
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try render(pixels: px, inset: 100, shadow: px >= 64, to: iconset.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: iconset.appendingPathComponent("Contents.json"))

// Google OAuth consent screen logo: square 120x120 PNG, full bleed.
try render(pixels: 120, inset: 0, shadow: false, to: root.appendingPathComponent("branding/google-oauth-logo-120.png"))
// Website: favicon, touch icon and hero icon.
try render(pixels: 64, inset: 0, shadow: false, to: root.appendingPathComponent("site/favicon.png"))
try render(pixels: 180, inset: 0, shadow: false, to: root.appendingPathComponent("site/apple-touch-icon.png"))
try render(pixels: 1024, inset: 100, shadow: true, to: root.appendingPathComponent("site/img/icon.png"))
// Social preview square.
try render(pixels: 512, inset: 0, shadow: false, to: root.appendingPathComponent("branding/gnative-logo-512.png"))
print("Icons written.")
