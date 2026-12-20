import AppKit
import CoreGraphics
import Foundation
import QuartzCore

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let projectDir = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let resourcesDir = projectDir.appendingPathComponent("Resources", isDirectory: true)
let icnsURL = resourcesDir.appendingPathComponent("AppIcon.icns")
let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("dotsay-iconset-\(UUID().uuidString)", isDirectory: true)
let iconsetDir = tempDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)

let previewDir = projectDir.appendingPathComponent("build", isDirectory: true)
let previewURL = previewDir.appendingPathComponent("dotsay_icon_preview.png")

func makeColor(hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r, g, b, alpha])!
}

/// Renders an exact Apple macOS continuous-curve squircle mask via CALayer.cornerCurve = .continuous.
func renderSquircleMask(size: Int, bodyRect: CGRect, cornerRadius: CGFloat) -> CGImage {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    let container = CALayer()
    container.frame = CGRect(x: 0, y: 0, width: size, height: size)
    container.backgroundColor = CGColor.clear

    let shape = CALayer()
    shape.frame = bodyRect
    shape.backgroundColor = makeColor(hex: 0xFFFFFF, alpha: 1.0)
    shape.cornerRadius = cornerRadius
    shape.cornerCurve = .continuous
    container.addSublayer(shape)

    container.render(in: ctx)
    return ctx.makeImage()!
}

func renderMasterIcon(size: Int = 1024) -> CGImage {
    let s = CGFloat(size)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    // Official Apple HIG macOS icon proportions: 824×824 centered inside 1024×1024 canvas
    let bodyRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let cornerRadius: CGFloat = 185.0

    let bodyMask = renderSquircleMask(size: size, bodyRect: bodyRect, cornerRadius: cornerRadius)

    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // 1. Soft authentic macOS drop shadow using the exact squircle silhouette
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -14),
        blur: 22,
        color: CGColor(colorSpace: colorSpace, components: [0, 0, 0, 0.28])
    )
    ctx.draw(bodyMask, in: CGRect(x: 0, y: 0, width: s, height: s))
    ctx.restoreGState()

    // 2. Clipped matte obsidian-charcoal vertical gradient fill
    ctx.saveGState()
    ctx.clip(to: CGRect(x: 0, y: 0, width: s, height: s), mask: bodyMask)

    let bgGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [makeColor(hex: 0x262830), makeColor(hex: 0x131418)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        bgGradient,
        start: CGPoint(x: s / 2, y: bodyRect.maxY),
        end: CGPoint(x: s / 2, y: bodyRect.minY),
        options: []
    )

    // Seamless top-to-bottom subtle ambient sheen (startRadius = 0 so zero center artifact)
    let topSheen = CGGradient(
        colorsSpace: colorSpace,
        colors: [makeColor(hex: 0xFFFFFF, alpha: 0.045), makeColor(hex: 0xFFFFFF, alpha: 0.0)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        topSheen,
        startCenter: CGPoint(x: s / 2, y: bodyRect.maxY),
        startRadius: 0,
        endCenter: CGPoint(x: s / 2, y: bodyRect.maxY - 120),
        endRadius: 620,
        options: []
    )
    ctx.restoreGState()

    // 3. Crisp 2px hairline inner rim highlight (outer squircle minus inset squircle)
    let rimLayerCtx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    let rimRect = bodyRect.insetBy(dx: 2.0, dy: 2.0)
    let innerMask = renderSquircleMask(size: size, bodyRect: rimRect, cornerRadius: cornerRadius - 2.0)
    rimLayerCtx.draw(bodyMask, in: CGRect(x: 0, y: 0, width: s, height: s))
    rimLayerCtx.setBlendMode(.destinationOut)
    rimLayerCtx.draw(innerMask, in: CGRect(x: 0, y: 0, width: s, height: s))
    let rimRingMask = rimLayerCtx.makeImage()!

    ctx.saveGState()
    ctx.clip(to: CGRect(x: 0, y: 0, width: s, height: s), mask: rimRingMask)
    let rimGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            makeColor(hex: 0xFFFFFF, alpha: 0.22),
            makeColor(hex: 0xFFFFFF, alpha: 0.09),
            makeColor(hex: 0xFFFFFF, alpha: 0.05)
        ] as CFArray,
        locations: [0.0, 0.45, 1.0]
    )!
    ctx.drawLinearGradient(
        rimGradient,
        start: CGPoint(x: s / 2, y: bodyRect.maxY),
        end: CGPoint(x: s / 2, y: bodyRect.minY),
        options: []
    )
    ctx.restoreGState()

    // 4. Four asymmetric vertical white pill bars + top-left coral-red dot (matching chosen reference)
    let barWidth: CGFloat = 68
    let barGap: CGFloat = 46
    let totalWidth = 4.0 * barWidth + 3.0 * barGap
    let startX = s / 2 - totalWidth / 2

    let bars: [(yMin: CGFloat, yMax: CGFloat)] = [
        (434, 602), // Column 1: short white bar (dot sits above)
        (358, 672), // Column 2: medium-tall white bar
        (282, 742), // Column 3: tallest white bar
        (434, 602)  // Column 4: short white bar (level with Column 1)
    ]

    let whiteGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [makeColor(hex: 0xFFFFFF), makeColor(hex: 0xEAECEF)] as CFArray,
        locations: [0.0, 1.0]
    )!

    let coralGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [makeColor(hex: 0xFA5247), makeColor(hex: 0xE0332C)] as CFArray,
        locations: [0.0, 1.0]
    )!

    for (index, span) in bars.enumerated() {
        let x = startX + CGFloat(index) * (barWidth + barGap)
        let barRect = CGRect(x: x, y: span.yMin, width: barWidth, height: span.yMax - span.yMin)
        let barPath = CGPath(
            roundedRect: barRect,
            cornerWidth: barWidth / 2,
            cornerHeight: barWidth / 2,
            transform: nil
        )

        ctx.saveGState()
        ctx.addPath(barPath)
        ctx.clip()
        ctx.drawLinearGradient(
            whiteGradient,
            start: CGPoint(x: barRect.midX, y: barRect.maxY),
            end: CGPoint(x: barRect.midX, y: barRect.minY),
            options: []
        )
        ctx.restoreGState()
    }

    // Top-left coral-red circular dot aligned with Column 1 center and Column 3 top
    let dotDiameter: CGFloat = 82
    let col1CenterX = startX + barWidth / 2
    let dotRect = CGRect(
        x: col1CenterX - dotDiameter / 2,
        y: 742 - dotDiameter,
        width: dotDiameter,
        height: dotDiameter
    )
    let dotPath = CGPath(ellipseIn: dotRect, transform: nil)
    ctx.saveGState()
    ctx.addPath(dotPath)
    ctx.clip()
    ctx.drawLinearGradient(
        coralGradient,
        start: CGPoint(x: dotRect.midX, y: dotRect.maxY),
        end: CGPoint(x: dotRect.midX, y: dotRect.minY),
        options: []
    )
    ctx.restoreGState()

    return ctx.makeImage()!
}

func savePNG(_ image: CGImage, width: Int, height: Int, to url: URL) throws {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let resized = ctx.makeImage() else {
        throw NSError(domain: "IconGen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to resize image"])
    }
    let rep = NSBitmapImageRep(cgImage: resized)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try data.write(to: url, options: .atomic)
}

func savePreviewSheet(_ master: CGImage, to url: URL) throws {
    let width = 1080
    let height = 560
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.interpolationQuality = .high

    // Left half: light macOS wallpaper tone
    ctx.setFillColor(makeColor(hex: 0xF2F3F7))
    ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))

    // Right half: dark macOS wallpaper tone
    ctx.setFillColor(makeColor(hex: 0x1A1C22))
    ctx.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height))

    // Large icon on both sides
    ctx.draw(master, in: CGRect(x: 90, y: 120, width: 360, height: 360))
    ctx.draw(master, in: CGRect(x: width / 2 + 90, y: 120, width: 360, height: 360))

    // Small Dock-scale previews (64px & 32px) underneath
    ctx.draw(master, in: CGRect(x: 196, y: 34, width: 64, height: 64))
    ctx.draw(master, in: CGRect(x: 294, y: 50, width: 32, height: 32))
    ctx.draw(master, in: CGRect(x: width / 2 + 196, y: 34, width: 64, height: 64))
    ctx.draw(master, in: CGRect(x: width / 2 + 294, y: 50, width: 32, height: 32))

    guard let out = ctx.makeImage() else {
        throw NSError(domain: "IconGen", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to build preview"])
    }
    let rep = NSBitmapImageRep(cgImage: out)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to encode preview PNG"])
    }
    try data.write(to: url, options: .atomic)
}

do {
    try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: previewDir, withIntermediateDirectories: true)

    let master = renderMasterIcon(size: 1024)

    let specs: [(name: String, px: Int)] = [
        ("icon_16x16.png", 16),
        ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32),
        ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512),
        ("icon_512x512@2x.png", 1024)
    ]

    for spec in specs {
        try savePNG(master, width: spec.px, height: spec.px, to: iconsetDir.appendingPathComponent(spec.name))
    }

    try savePreviewSheet(master, to: previewURL)

    if FileManager.default.fileExists(atPath: icnsURL.path) {
        try FileManager.default.removeItem(at: icnsURL)
    }

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    proc.arguments = ["-c", "icns", iconsetDir.path, "-o", icnsURL.path]
    try proc.run()
    proc.waitUntilExit()

    guard proc.terminationStatus == 0 else {
        throw NSError(domain: "IconGen", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "iconutil failed"])
    }

    try? FileManager.default.removeItem(at: tempDir)
    print("ICON_GENERATED:", icnsURL.path)
    print("PREVIEW_GENERATED:", previewURL.path)
} catch {
    try? FileManager.default.removeItem(at: tempDir)
    fputs("ERROR: \(error)\n", stderr)
    exit(1)
}
