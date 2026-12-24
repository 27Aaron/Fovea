#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Usage: swift scripts/generate-icon.swift [output-icns-path]

let outputPath: String = {
    if CommandLine.arguments.count > 1 {
        return CommandLine.arguments[1]
    }
    let cwd = FileManager.default.currentDirectoryPath
    return (cwd as NSString).appendingPathComponent("Resources/AppIcon.icns")
}()

let outputURL = URL(fileURLWithPath: outputPath)
let tempRoot = FileManager.default.temporaryDirectory
    .appendingPathComponent("fovea-icon-\(UUID().uuidString)", isDirectory: true)
let iconsetURL = tempRoot.appendingPathComponent("AppIcon.iconset", isDirectory: true)

func drawIcon(pixelSize: Int) -> NSBitmapImageRep? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    defer { NSGraphicsContext.restoreGraphicsState() }

    let ctx = nsCtx.cgContext
    let s = CGFloat(pixelSize)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let colorSpace = CGColorSpaceCreateDeviceRGB()

    // macOS app icon inset (~82% canvas inside the 1024px grid).
    let inset = s * 0.09
    let cardRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = cardRect.width * 0.225
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.02),
        blur: s * 0.045,
        color: NSColor(calibratedWhite: 0, alpha: 0.35).cgColor
    )
    ctx.addPath(cardPath)
    ctx.setFillColor(NSColor(calibratedRed: 0.07, green: 0.10, blue: 0.20, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()

    let bgColors = [
        CGColor(colorSpace: colorSpace, components: [0.06, 0.09, 0.20, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [0.09, 0.21, 0.42, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [0.10, 0.48, 0.64, 1.0])!
    ] as CFArray
    if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: cardRect.minX, y: cardRect.minY),
            end: CGPoint(x: cardRect.maxX, y: cardRect.maxY),
            options: []
        )
    }

    let glowColors = [
        CGColor(colorSpace: colorSpace, components: [0.38, 0.88, 1.0, 0.42])!,
        CGColor(colorSpace: colorSpace, components: [0.38, 0.88, 1.0, 0.0])!
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        let glowCenter = CGPoint(x: s * 0.50, y: s * 0.57)
        ctx.drawRadialGradient(
            glow,
            startCenter: glowCenter,
            startRadius: 0,
            endCenter: glowCenter,
            endRadius: cardRect.width * 0.55,
            options: []
        )
    }

    ctx.addPath(cardPath)
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.24])!)
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.strokePath()
    ctx.restoreGState()

    let standWidth = s * 0.14
    let standHeight = s * 0.095
    let standRect = CGRect(
        x: (s - standWidth) * 0.5,
        y: s * 0.235,
        width: standWidth,
        height: standHeight
    )
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.85, 0.91, 0.96, 0.88])!)
    ctx.fill(standRect)

    let baseWidth = s * 0.31
    let baseHeight = s * 0.036
    let baseRect = CGRect(
        x: (s - baseWidth) * 0.5,
        y: s * 0.215,
        width: baseWidth,
        height: baseHeight
    )
    let basePath = CGPath(
        roundedRect: baseRect,
        cornerWidth: baseHeight * 0.5,
        cornerHeight: baseHeight * 0.5,
        transform: nil
    )
    ctx.addPath(basePath)
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.92, 0.96, 1.0, 0.95])!)
    ctx.fillPath()

    let monitorW = s * 0.62
    let monitorH = s * 0.42
    let monitorRect = CGRect(
        x: (s - monitorW) * 0.5,
        y: s * 0.325,
        width: monitorW,
        height: monitorH
    )
    let monitorRadius = s * 0.05
    let monitorPath = CGPath(
        roundedRect: monitorRect,
        cornerWidth: monitorRadius,
        cornerHeight: monitorRadius,
        transform: nil
    )

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.014),
        blur: s * 0.035,
        color: NSColor(calibratedWhite: 0, alpha: 0.40).cgColor
    )
    ctx.addPath(monitorPath)
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.95, 0.97, 1.0, 0.96])!)
    ctx.fillPath()
    ctx.restoreGState()

    let bezel = max(1.5, s * 0.03)
    let screenRect = monitorRect.insetBy(dx: bezel, dy: bezel)
    let screenRadius = max(1.0, monitorRadius - bezel * 0.6)
    let screenPath = CGPath(
        roundedRect: screenRect,
        cornerWidth: screenRadius,
        cornerHeight: screenRadius,
        transform: nil
    )

    ctx.saveGState()
    ctx.addPath(screenPath)
    ctx.clip()

    let screenColors = [
        CGColor(colorSpace: colorSpace, components: [0.06, 0.12, 0.26, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [0.11, 0.28, 0.54, 1.0])!
    ] as CFArray
    if let screenGrad = CGGradient(colorsSpace: colorSpace, colors: screenColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            screenGrad,
            start: CGPoint(x: screenRect.minX, y: screenRect.minY),
            end: CGPoint(x: screenRect.maxX, y: screenRect.maxY),
            options: []
        )
    }

    let sunCenter = CGPoint(x: screenRect.midX, y: screenRect.midY + screenRect.height * 0.13)
    let sunCoreR = screenRect.height * 0.135
    let rayInner = sunCoreR * 1.48
    let rayOuter = sunCoreR * 2.02
    let rayLineWidth = max(1.0, s * 0.016)

    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1.0, 0.93, 0.56, 0.98])!)
    ctx.setLineWidth(rayLineWidth)
    ctx.setLineCap(.round)
    for i in 0..<8 {
        let angle = CGFloat(i) * (.pi / 4.0)
        let p0 = CGPoint(x: sunCenter.x + cos(angle) * rayInner, y: sunCenter.y + sin(angle) * rayInner)
        let p1 = CGPoint(x: sunCenter.x + cos(angle) * rayOuter, y: sunCenter.y + sin(angle) * rayOuter)
        ctx.move(to: p0)
        ctx.addLine(to: p1)
    }
    ctx.strokePath()

    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1.0, 0.95, 0.65, 1.0])!)
    ctx.fillEllipse(in: CGRect(
        x: sunCenter.x - sunCoreR,
        y: sunCenter.y - sunCoreR,
        width: sunCoreR * 2,
        height: sunCoreR * 2
    ))

    let trackW = screenRect.width * 0.72
    let trackH = max(2.0, screenRect.height * 0.165)
    let trackRect = CGRect(
        x: screenRect.midX - trackW * 0.5,
        y: screenRect.minY + screenRect.height * 0.14,
        width: trackW,
        height: trackH
    )
    let trackPath = CGPath(roundedRect: trackRect, cornerWidth: trackH * 0.5, cornerHeight: trackH * 0.5, transform: nil)
    ctx.addPath(trackPath)
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.22])!)
    ctx.fillPath()

    let fillW = trackW * 0.72
    let fillRect = CGRect(x: trackRect.minX, y: trackRect.minY, width: fillW, height: trackH)
    let fillPath = CGPath(roundedRect: fillRect, cornerWidth: trackH * 0.5, cornerHeight: trackH * 0.5, transform: nil)
    ctx.addPath(fillPath)
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.96, 0.99, 1.0, 0.96])!)
    ctx.fillPath()

    ctx.restoreGState()
    return rep
}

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

enum IconGenError: Error, CustomStringConvertible {
    case renderFailed(String)
    case iconutilFailed(Int32)

    var description: String {
        switch self {
        case .renderFailed(let name): return "failed to render \(name)"
        case .iconutilFailed(let code): return "iconutil exited with status \(code)"
        }
    }
}

do {
    let fm = FileManager.default
    try fm.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tempRoot) }

    for spec in specs {
        guard let rep = drawIcon(pixelSize: spec.px),
              let png = rep.representation(using: .png, properties: [:]) else {
            throw IconGenError.renderFailed(spec.name)
        }
        try png.write(to: iconsetURL.appendingPathComponent(spec.name))
    }

    try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    proc.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]
    try proc.run()
    proc.waitUntilExit()
    guard proc.terminationStatus == 0 else {
        throw IconGenError.iconutilFailed(proc.terminationStatus)
    }

    print("Generated icon: \(outputURL.path)")
} catch let err as IconGenError {
    fputs("error: \(err.description)\n", stderr)
    if case .iconutilFailed(let code) = err {
        exit(code)
    }
    exit(1)
} catch {
    fputs("error: \(error)\n", stderr)
    exit(1)
}
