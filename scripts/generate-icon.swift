#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

/// Renders Helldive's Resplendent Data Tactile 5x5 Voxel Matrix macOS App Icon at 1024x1024
/// and compiles a full Retina `.icns` bundle via `iconutil`.

func makeCGColor(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r, g, b, a])!
}

func renderIcon(size: Int) -> CGImage? {
    let s = CGFloat(size)
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    // Flip to top-left origin for intuitive layout math
    ctx.translateBy(x: 0, y: s)
    ctx.scaleBy(x: 1, y: -1)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let scale = s / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    // Standard macOS icon squircle canvas: 824x824 centered inside 1024x1024
    let pad: CGFloat = 100.0
    let bodySize: CGFloat = 824.0
    let bodyRect = CGRect(x: pad, y: pad, width: bodySize, height: bodySize)
    let bodyR: CGFloat = 186.0
    let wallH: CGFloat = 24.0

    let facePath = CGPath(roundedRect: bodyRect, cornerWidth: bodyR, cornerHeight: bodyR, transform: nil)
    let wallRect = bodyRect.offsetBy(dx: 0, dy: wallH)
    let wallPath = CGPath(roundedRect: wallRect, cornerWidth: bodyR, cornerHeight: bodyR, transform: nil)

    // 1. Standing tactile physical wall + soft indigo drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -26), blur: 48, color: makeCGColor(0.082, 0.082, 0.173, 0.34))
    ctx.addPath(wallPath)
    ctx.setFillColor(makeCGColor(0.816, 0.816, 0.875, 1.0)) // #D0D0DF physical lower wall
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Crisp white tactile hardware faceplate (#FFFFFF -> subtle cool bottom shade)
    ctx.saveGState()
    ctx.addPath(facePath)
    ctx.clip()
    let faceColors = [
        makeCGColor(1.000, 1.000, 1.000, 1.0),
        makeCGColor(0.949, 0.949, 0.980, 1.0),
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: faceColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: 512, y: bodyRect.minY),
            end: CGPoint(x: 512, y: bodyRect.maxY),
            options: []
        )
    }
    ctx.restoreGState()

    // Inner white specular rim + outer crisp indigo hairline
    let innerRect = bodyRect.insetBy(dx: 7, dy: 7)
    let innerPath = CGPath(roundedRect: innerRect, cornerWidth: bodyR - 7, cornerHeight: bodyR - 7, transform: nil)
    ctx.addPath(innerPath)
    ctx.setStrokeColor(makeCGColor(1, 1, 1, 0.95))
    ctx.setLineWidth(10)
    ctx.strokePath()

    ctx.addPath(facePath)
    ctx.setStrokeColor(makeCGColor(0.082, 0.082, 0.173, 0.16))
    ctx.setLineWidth(6)
    ctx.strokePath()

    // 3. Recessed obsidian glass tube (concentric inside the tactile faceplate!)
    let bezelInset: CGFloat = 86.0
    let screenRect = bodyRect.insetBy(dx: bezelInset, dy: bezelInset)
    let screenR: CGFloat = bodyR - bezelInset + 10.0
    let screenPath = CGPath(roundedRect: screenRect, cornerWidth: screenR, cornerHeight: screenR, transform: nil)

    // Lit white bottom lip catching overhead light under recessed socket
    let lipPath = CGPath(roundedRect: screenRect.offsetBy(dx: 0, dy: 10), cornerWidth: screenR, cornerHeight: screenR, transform: nil)
    ctx.addPath(lipPath)
    ctx.setFillColor(makeCGColor(1, 1, 1, 0.96))
    ctx.fillPath()

    // Clip to obsidian screen interior
    ctx.saveGState()
    ctx.addPath(screenPath)
    ctx.clip()

    // Deep #04060C obsidian tube floor with subtle radial depth
    ctx.setFillColor(makeCGColor(0.016, 0.024, 0.047, 1.0))
    ctx.fill(screenRect)

    // 4. 5x5 3D Voxel "Eric Matrix" forming a crisp lifted H / diving pulse in Brand Violet + Brand Gold center
    // Row 0..4, Col 0..4 height map (iconic H emblem + lifted center gold core)
    let levels: [[CGFloat]] = [
        [0.86, 0.12, 0.00, 0.12, 0.86],
        [0.94, 0.24, 0.34, 0.24, 0.94],
        [1.00, 0.88, 1.00, 0.88, 1.00],
        [0.94, 0.24, 0.34, 0.24, 0.94],
        [0.86, 0.12, 0.00, 0.12, 0.86],
    ]

    let tubeRGB = (r: CGFloat(0.016), g: CGFloat(0.024), b: CGFloat(0.047))
    let violetRGB = (r: CGFloat(0.635), g: CGFloat(0.498), b: CGFloat(0.969)) // #A27FF7 lifted Brand Violet
    let goldRGB = (r: CGFloat(0.980), g: CGFloat(0.788), b: CGFloat(0.318))   // #FAC951 Brand Gold core

    let pitch = screenRect.width / 6.0
    let brick = pitch * 0.74
    let riseMax = pitch * 0.56
    let drop = pitch * 0.24
    let brickR = brick * 0.14
    let edgeH = brick * 0.10

    for row in 0..<5 {
        let dy = CGFloat(row) - 2.0
        for col in 0..<5 {
            let dx = CGFloat(col) - 2.0
            let level = levels[row][col]
            let isCenterCore = (row == 2 && col == 2)
            let lift = isCenterCore ? goldRGB : violetRGB
            let base = (
                r: tubeRGB.r * 0.88 + lift.r * 0.12,
                g: tubeRGB.g * 0.88 + lift.g * 0.12,
                b: tubeRGB.b * 0.88 + lift.b * 0.12
            )

            let x = screenRect.midX + dx * pitch - brick * 0.5
            let y = screenRect.midY + drop + dy * pitch - brick * 0.5
            let rise = level * riseMax
            let top = y - rise

            let r1 = base.r * (1.0 - level) + lift.r * level
            let g1 = base.g * (1.0 - level) + lift.g * level
            let b1 = base.b * (1.0 - level) + lift.b * level

            // Shaded 3D front wall
            if rise > 1.0 {
                let shade = 0.46 * level
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
                ctx.setFillColor(makeCGColor(r1 * (1.0 - shade), g1 * (1.0 - shade), b1 * (1.0 - shade), 1.0))
                let wall = CGRect(x: x, y: top + brick - brickR * 0.5, width: brick, height: rise + brickR * 0.5)
                let wPath = CGPath(roundedRect: wall, cornerWidth: brickR * 0.6, cornerHeight: brickR * 0.6, transform: nil)
                ctx.addPath(wPath)
                ctx.fillPath()
            }

            // Rounded lifted top face with soft glow
            if level > 0.15 {
                ctx.setShadow(offset: .zero, blur: 28.0 * level, color: makeCGColor(lift.r, lift.g, lift.b, 0.72))
            } else {
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
            }
            let topRect = CGRect(x: x, y: top, width: brick, height: brick)
            let topPath = CGPath(roundedRect: topRect, cornerWidth: brickR, cornerHeight: brickR, transform: nil)
            ctx.addPath(topPath)
            ctx.setFillColor(makeCGColor(r1, g1, b1, 1.0))
            ctx.fillPath()

            // Crisp overhead specular top edge strip
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            let edgeAlpha = 0.52 * (0.14 + 0.86 * level)
            ctx.setFillColor(makeCGColor(1, 1, 1, edgeAlpha))
            ctx.fill(CGRect(x: x + brickR, y: top, width: brick - 2 * brickR, height: edgeH))
        }
    }

    // 5. Diagonal glass reflection across the recessed obsidian tube
    let glassColors = [
        makeCGColor(1, 1, 1, 0.16),
        makeCGColor(1, 1, 1, 0.0),
    ] as CFArray
    if let glassGrad = CGGradient(colorsSpace: cs, colors: glassColors, locations: [0.0, 0.48]) {
        ctx.drawLinearGradient(
            glassGrad,
            start: CGPoint(x: screenRect.minX + screenRect.width * 0.12, y: screenRect.minY),
            end: CGPoint(x: screenRect.maxX - screenRect.width * 0.10, y: screenRect.maxY),
            options: []
        )
    }
    ctx.restoreGState()

    // Recessed dark inner rim around obsidian screen
    ctx.addPath(screenPath)
    ctx.setStrokeColor(makeCGColor(0, 0, 0, 0.88))
    ctx.setLineWidth(14)
    ctx.strokePath()

    return ctx.makeImage()
}

func savePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try data.write(to: url)
}

let args = CommandLine.arguments
let outIcnsPath = args.count > 1 ? args[1] : "Resources/AppIcon.icns"
let previewPath = args.count > 2 ? args[2] : nil

let fm = FileManager.default
let outURL = URL(fileURLWithPath: outIcnsPath)
try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

let tmpDir = fm.temporaryDirectory.appendingPathComponent("helldive-icon-\(UUID().uuidString)", isDirectory: true)
let iconsetURL = tmpDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try fm.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: tmpDir) }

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
    ("icon_512x512@2x.png", 1024),
]

var cached: [Int: CGImage] = [:]
for spec in specs {
    let img: CGImage
    if let existing = cached[spec.px] {
        img = existing
    } else {
        guard let rendered = renderIcon(size: spec.px) else {
            fatalError("Failed to render \(spec.px)x\(spec.px)")
        }
        cached[spec.px] = rendered
        img = rendered
    }
    try savePNG(img, to: iconsetURL.appendingPathComponent(spec.name))
}

if let previewPath, let img512 = cached[512] {
    try savePNG(img512, to: URL(fileURLWithPath: previewPath))
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetURL.path, "-o", outURL.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fatalError("iconutil failed with status \(proc.terminationStatus)")
}
print("Generated \(outURL.path)")
