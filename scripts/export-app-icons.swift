import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Run from any directory: swift scripts/export-app-icons.swift
// The approved artwork is kept outside app resources; only catalog exports ship.
enum IconExportError: Error { case source, context, image, destination }

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func render(_ image: CGImage, size: Int, macFrame: Bool = false, alpha: Bool) throws -> CGImage {
    let alphaInfo: CGImageAlphaInfo = alpha ? .premultipliedLast : .noneSkipLast
    guard let context = CGContext(data: nil, width: size, height: size,
        bitsPerComponent: 8, bytesPerRow: size * 4, space: colorSpace,
        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | alphaInfo.rawValue) else {
        throw IconExportError.context
    }
    let canvas = CGRect(x: 0, y: 0, width: size, height: size)
    context.clear(canvas)
    context.interpolationQuality = .high
    let bounds: CGRect
    if macFrame {
        // Match the existing Mac icon's inset and corner radius at 1024 points.
        let scale = CGFloat(size) / 1024
        bounds = canvas.insetBy(dx: 100 * scale, dy: 100 * scale)
        context.addPath(CGPath(roundedRect: bounds, cornerWidth: 185 * scale,
            cornerHeight: 185 * scale, transform: nil))
        context.clip()
    } else {
        bounds = canvas
    }
    context.draw(image, in: bounds)
    guard let result = context.makeImage() else { throw IconExportError.image }
    return result
}

func save(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL,
        UTType.png.identifier as CFString, 1, nil) else { throw IconExportError.destination }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw IconExportError.destination }
    print("Exported \(url.lastPathComponent): \(image.width)×\(image.height)")
}

do {
    let sourceURL = root.appendingPathComponent("Branding/AppIcon.png")
    guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
          let artwork = CGImageSourceCreateImageAtIndex(source, 0, nil),
          artwork.width == artwork.height, artwork.width >= 1024 else { throw IconExportError.source }
    let ios = try render(artwork, size: 1024, alpha: false)
    try save(ios, to: root.appendingPathComponent("Resources/iOS/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"))
    let mark = try render(artwork, size: 512, alpha: false)
    for platform in ["iOS", "macOS"] {
        try save(mark, to: root.appendingPathComponent("Resources/\(platform)/Assets.xcassets/TroupeMark.imageset/TroupeMark.png"))
    }
    let mac = try render(artwork, size: 1024, macFrame: true, alpha: true)
    for size in [16, 32, 64, 128, 256, 512, 1024] {
        let image = size == 1024 ? mac : try render(mac, size: size, alpha: true)
        try save(image, to: root.appendingPathComponent("Resources/macOS/Assets.xcassets/AppIcon.appiconset/AppIcon-\(size).png"))
    }
} catch {
    fputs("Could not export Troupe app icons: \(error)\n", stderr)
    exit(1)
}
