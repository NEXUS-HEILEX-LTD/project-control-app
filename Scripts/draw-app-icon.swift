// Draws Resources/AppIcon.icns: the mark the app gives a project, with a ring
// that runs and an amber disc that asks for the owner.
//
//     swift Scripts/draw-app-icon.swift
import AppKit
import SwiftUI

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Apple's macOS grid: an 824-point body on a 1024-point canvas.
func draw(_ context: CGContext) {
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = RoundedRectangle(cornerRadius: 186, style: .continuous).path(in: body).cgPath
    let center = CGPoint(x: 512, y: 512)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 26, color: color(0x000000, 0.3))
    context.addPath(shape); context.setFillColor(color(0x1D2538)); context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(shape); context.clip()
    context.drawLinearGradient(CGGradient(colorsSpace: space, colors: [color(0x3B4B70), color(0x182034)] as CFArray, locations: [0, 1])!,
        start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    context.restoreGState()

    // The ring: a faint track, and the part that runs.
    context.setLineWidth(62); context.setLineCap(.round)
    context.setStrokeColor(color(0xFFFFFF, 0.15))
    context.addArc(center: center, radius: 252, startAngle: 0, endAngle: 2 * .pi, clockwise: false); context.strokePath()
    context.setStrokeColor(color(0x4C9BFF))
    context.addArc(center: center, radius: 252, startAngle: .pi * 0.5, endAngle: .pi * 1.22, clockwise: false); context.strokePath()

    // The project.
    context.setFillColor(color(0xF1F5FF))
    context.addArc(center: center, radius: 158, startAngle: 0, endAngle: 2 * .pi, clockwise: false); context.fillPath()

    // The disc that asks, with the body showing through the gap around it.
    let badge = CGPoint(x: 512 + 178, y: 512 - 178)
    context.saveGState()
    context.addArc(center: badge, radius: 136, startAngle: 0, endAngle: 2 * .pi, clockwise: false); context.clip()
    context.drawLinearGradient(CGGradient(colorsSpace: space, colors: [color(0x3B4B70), color(0x182034)] as CFArray, locations: [0, 1])!,
        start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    context.restoreGState()
    context.setFillColor(color(0xFF9F2E))
    context.addArc(center: badge, radius: 104, startAngle: 0, endAngle: 2 * .pi, clockwise: false); context.fillPath()
}

func png(_ pixels: Int) -> Data {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    draw(context)
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset", isDirectory: true)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: set) }
for points in [16, 32, 128, 256, 512] {
    try png(points).write(to: set.appendingPathComponent("icon_\(points)x\(points).png"))
    try png(points * 2).write(to: set.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["--convert", "icns", "--output", root.appendingPathComponent("Resources/AppIcon.icns").path, set.path]
try tool.run(); tool.waitUntilExit()
guard tool.terminationStatus == 0 else { fatalError("iconutil failed") }
print("Resources/AppIcon.icns")
