#!/usr/bin/env swift
//
// make-icon.swift — builds the Mac app icon from the iPhone app's icon, so the
// two apps look like the one product they are. The iPhone icon is a full-bleed
// square; a Mac icon sits on Apple's grid, a rounded square 824 of 1024 wide.
//
// Usage, from Mac/: swift scripts/make-icon.swift
//
import AppKit

let source = "../App/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
let outputDir = "SimplePolish/Assets.xcassets/AppIcon.appiconset"

guard let artwork = NSImage(contentsOfFile: source) else {
    fatalError("Could not read \(source)")
}

func drawIcon(pixels: Int) -> Data {
    let size = CGFloat(pixels)
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { fatalError("Could not make a \(pixels)px bitmap") }
    // Drawn in sRGB, the space the iPhone icon is in, so its colours don't shift.
    guard let canvas = bitmap.retagging(with: .sRGB) else { fatalError("Could not tag a \(pixels)px bitmap as sRGB") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
    NSGraphicsContext.current?.imageInterpolation = .high
    let inset = size * 100 / 1024
    let tile = NSRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
    let radius = tile.width * 185.4 / 824
    NSBezierPath(roundedRect: tile, xRadius: radius, yRadius: radius).addClip()
    artwork.draw(in: tile)
    NSGraphicsContext.restoreGraphicsState()
    guard let png = canvas.representation(using: .png, properties: [:]) else {
        fatalError("Could not encode a \(pixels)px PNG")
    }
    return png
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        let url = URL(fileURLWithPath: outputDir).appendingPathComponent(name)
        try drawIcon(pixels: points * scale).write(to: url)
        print("wrote \(name)")
    }
}
