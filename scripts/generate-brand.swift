#!/usr/bin/env swift
// Original NodeNook geometry. No source images, third-party marks or bundled fonts.
// Run from the repository root: swift -module-cache-path .build/brand-module-cache scripts/generate-brand.swift
import AppKit
import Foundation

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let brand = root.appendingPathComponent("Assets/Brand", isDirectory: true)
let iconset = root.appendingPathComponent(".build/NodeNook.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: brand, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

let graphite = NSColor(srgbRed: 0.149, green: 0.149, blue: 0.149, alpha: 1)
let silver = NSColor(srgbRed: 0.780, green: 0.780, blue: 0.780, alpha: 1)
let white = NSColor(srgbRed: 0.961, green: 0.961, blue: 0.961, alpha: 1)

func icon(_ size: Int) throws -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let scale = CGFloat(size) / 1024
    let transform = NSAffineTransform()
    transform.scale(by: scale)
    transform.concat()
    graphite.setFill()
    NSBezierPath(roundedRect: NSRect(x: 64, y: 64, width: 896, height: 896), xRadius: 200, yRadius: 200).fill()
    white.withAlphaComponent(0.12).setStroke()
    let inset = NSBezierPath(roundedRect: NSRect(x: 87, y: 87, width: 850, height: 850), xRadius: 178, yRadius: 178)
    inset.lineWidth = 2
    inset.stroke()
    let n = NSBezierPath()
    n.move(to: NSPoint(x: 320, y: 320))
    n.line(to: NSPoint(x: 320, y: 704))
    n.line(to: NSPoint(x: 704, y: 320))
    n.line(to: NSPoint(x: 704, y: 704))
    n.lineWidth = 78
    n.lineCapStyle = .round
    n.lineJoinStyle = .round
    white.setStroke()
    n.stroke()
    silver.setFill()
    for point in [NSPoint(x: 320, y: 320), NSPoint(x: 320, y: 704), NSPoint(x: 704, y: 320), NSPoint(x: 704, y: 704)] {
        NSBezierPath(ovalIn: NSRect(x: point.x - 41, y: point.y - 41, width: 82, height: 82)).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for pointSize in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let suffix = factor == 1 ? "" : "@2x"
        try icon(pointSize * factor).write(to: iconset.appendingPathComponent("icon_\(pointSize)x\(pointSize)\(suffix).png"))
    }
}
try icon(1024).write(to: brand.appendingPathComponent("app-icon.png"))
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["--convert", "icns", iconset.path, "--output", root.appendingPathComponent("Assets/AppIcon/NodeNook.icns").path]
try process.run()
process.waitUntilExit()
guard process.terminationStatus == 0 else { fatalError("iconutil failed") }
print("Generated original NodeNook icon and ICNS from source geometry.")
