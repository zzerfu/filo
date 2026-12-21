import AppKit
import CoreGraphics
import Foundation

// Renders a crisp macOS app icon matching Filo's brand imagery:
// a rounded Finder-style blue folder layered with browser tabs and a flowing arc.
func renderIcon(size: Int) -> NSImage {
    let s = CGFloat(size)
    let image = NSImage(size: NSSize(width: s, height: s))
    image.lockFocus()

    guard let ctx = NSGraphicsContext.current?.cgContext else {
        image.unlockFocus()
        return image
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS icon safe inset (~10% padding)
    let pad = s * 0.095
    let canvas = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let outerRadius = canvas.width * 0.225
    let basePath = CGPath(roundedRect: canvas, cornerWidth: outerRadius, cornerHeight: outerRadius, transform: nil)

    // Soft drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.018), blur: s * 0.045, color: NSColor.black.withAlphaComponent(0.24).cgColor)
    ctx.setFillColor(NSColor(calibratedRed: 0.94, green: 0.96, blue: 0.99, alpha: 1.0).cgColor)
    ctx.addPath(basePath)
    ctx.fillPath()
    ctx.restoreGState()

    // Base rounded squircle gradient (clean frosted silver-blue sky)
    ctx.saveGState()
    ctx.addPath(basePath)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        NSColor(calibratedRed: 0.97, green: 0.985, blue: 1.0, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.84, green: 0.91, blue: 0.99, alpha: 1.0).cgColor
    ] as CFArray
    if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: canvas.midX, y: canvas.maxY),
            end: CGPoint(x: canvas.midX, y: canvas.minY),
            options: []
        )
    }

    // Back folder tab silhouette (deeper Finder blue)
    let folderX = canvas.minX + canvas.width * 0.14
    let folderW = canvas.width * 0.72
    let folderBottom = canvas.minY + canvas.height * 0.19
    let folderH = canvas.height * 0.56
    let folderTop = folderBottom + folderH
    let r = canvas.width * 0.065

    let backPath = CGMutablePath()
    backPath.move(to: CGPoint(x: folderX + r, y: folderBottom))
    backPath.addArc(tangent1End: CGPoint(x: folderX + folderW, y: folderBottom), tangent2End: CGPoint(x: folderX + folderW, y: folderTop), radius: r)
    backPath.addArc(tangent1End: CGPoint(x: folderX + folderW, y: folderTop - folderH * 0.12), tangent2End: CGPoint(x: folderX, y: folderTop - folderH * 0.12), radius: r)
    backPath.addLine(to: CGPoint(x: folderX + folderW * 0.44, y: folderTop - folderH * 0.12))
    backPath.addCurve(
        to: CGPoint(x: folderX + folderW * 0.34, y: folderTop),
        control1: CGPoint(x: folderX + folderW * 0.40, y: folderTop - folderH * 0.12),
        control2: CGPoint(x: folderX + folderW * 0.39, y: folderTop)
    )
    backPath.addArc(tangent1End: CGPoint(x: folderX, y: folderTop), tangent2End: CGPoint(x: folderX, y: folderBottom), radius: r * 0.85)
    backPath.addArc(tangent1End: CGPoint(x: folderX, y: folderBottom), tangent2End: CGPoint(x: folderX + folderW, y: folderBottom), radius: r)
    backPath.closeSubpath()

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.025, color: NSColor(calibratedRed: 0.08, green: 0.32, blue: 0.65, alpha: 0.25).cgColor)
    let backColors = [
        NSColor(calibratedRed: 0.22, green: 0.57, blue: 0.96, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.10, green: 0.42, blue: 0.84, alpha: 1.0).cgColor
    ] as CFArray
    ctx.addPath(backPath)
    ctx.clip()
    if let g = CGGradient(colorsSpace: colorSpace, colors: backColors, locations: [0, 1]) {
        ctx.drawLinearGradient(g, start: CGPoint(x: folderX, y: folderTop), end: CGPoint(x: folderX, y: folderBottom), options: [])
    }
    ctx.restoreGState()

    // Layered browser-tab cards peeking out above front flap (suggesting stacked tabs / F rhythm)
    let tab1Rect = CGRect(x: folderX + folderW * 0.09, y: folderBottom + folderH * 0.48, width: folderW * 0.80, height: folderH * 0.34)
    let tab1Path = CGPath(roundedRect: tab1Rect, cornerWidth: r * 0.6, cornerHeight: r * 0.6, transform: nil)
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.92).cgColor)
    ctx.addPath(tab1Path)
    ctx.fillPath()

    let tab2Rect = CGRect(x: folderX + folderW * 0.16, y: folderBottom + folderH * 0.36, width: folderW * 0.72, height: folderH * 0.34)
    let tab2Path = CGPath(roundedRect: tab2Rect, cornerWidth: r * 0.6, cornerHeight: r * 0.6, transform: nil)
    ctx.setFillColor(NSColor(calibratedRed: 0.86, green: 0.94, blue: 1.0, alpha: 0.96).cgColor)
    ctx.addPath(tab2Path)
    ctx.fillPath()

    // Front folder flap (bright Finder-sky blue gradient)
    let frontRect = CGRect(x: folderX, y: folderBottom, width: folderW, height: folderH * 0.70)
    let frontPath = CGPath(roundedRect: frontRect, cornerWidth: r, cornerHeight: r, transform: nil)
    ctx.saveGState()
    ctx.addPath(frontPath)
    ctx.clip()
    let frontColors = [
        NSColor(calibratedRed: 0.42, green: 0.77, blue: 1.0, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.17, green: 0.54, blue: 0.94, alpha: 1.0).cgColor
    ] as CFArray
    if let g = CGGradient(colorsSpace: colorSpace, colors: frontColors, locations: [0, 1]) {
        ctx.drawLinearGradient(g, start: CGPoint(x: frontRect.midX, y: frontRect.maxY), end: CGPoint(x: frontRect.midX, y: frontRect.minY), options: [])
    }

    // Subtle flowing arc across the folder front
    ctx.setLineCap(.round)
    ctx.setLineWidth(max(1.5, s * 0.042))
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.92).cgColor)
    let arcPath = CGMutablePath()
    arcPath.move(to: CGPoint(x: frontRect.minX + frontRect.width * 0.22, y: frontRect.minY + frontRect.height * 0.26))
    arcPath.addCurve(
        to: CGPoint(x: frontRect.minX + frontRect.width * 0.80, y: frontRect.minY + frontRect.height * 0.72),
        control1: CGPoint(x: frontRect.minX + frontRect.width * 0.34, y: frontRect.minY + frontRect.height * 0.72),
        control2: CGPoint(x: frontRect.minX + frontRect.width * 0.58, y: frontRect.minY + frontRect.height * 0.42)
    )
    ctx.addPath(arcPath)
    ctx.strokePath()

    // Crisp minimal dot accent at arc end (motion cue)
    let dotR = max(1.0, s * 0.028)
    let dotCenter = CGPoint(x: frontRect.minX + frontRect.width * 0.80, y: frontRect.minY + frontRect.height * 0.72)
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fillEllipse(in: CGRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR, width: dotR * 2, height: dotR * 2))

    ctx.restoreGState()

    // Inner hairline highlight around base squircle
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.7).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.008))
    ctx.addPath(basePath)
    ctx.strokePath()

    ctx.restoreGState()
    image.unlockFocus()
    return image
}

let outputDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Filo.iconset"
let fm = FileManager.default
try? fm.removeItem(atPath: outputDir)
try fm.createDirectory(atPath: outputDir, withIntermediateDirectories: true)

let specs: [(String, Int)] = [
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

for (filename, px) in specs {
    let img = renderIcon(size: px)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { continue }
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    img.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
    NSGraphicsContext.restoreGraphicsState()

    if let png = rep.representation(using: .png, properties: [:]) {
        let dest = URL(fileURLWithPath: outputDir).appendingPathComponent(filename)
        try png.write(to: dest)
    }
}

print("Generated iconset at \(outputDir)")
