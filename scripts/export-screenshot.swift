import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Simulator PNGs can declare an alpha channel even when every pixel is opaque.
// Re-encode those native pixels as RGB PNG; refuse actual transparency rather
// than changing the screenshot's background or appearance.
enum ExportError: Error { case arguments, image, transparency, write }

func exportScreenshot(input: URL, output: URL) throws {
    guard let source = CGImageSourceCreateWithURL(input as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          image.width > 0, image.height > 0, image.width <= 8192, image.height <= 8192 else { throw ExportError.image }
    let space: CGColorSpace
    if let original = image.colorSpace, original.model == .rgb { space = original }
    else { space = CGColorSpaceCreateDeviceRGB() }
    let count = image.width * image.height
    var rgba = [UInt8](repeating: 0, count: count * 4)
    try rgba.withUnsafeMutableBytes { bytes in
        guard let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ExportError.image }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    var rgb = [UInt8](repeating: 0, count: count * 3)
    for pixel in 0..<count {
        guard rgba[pixel * 4 + 3] == 255 else { throw ExportError.transparency }
        rgb[pixel * 3] = rgba[pixel * 4]
        rgb[pixel * 3 + 1] = rgba[pixel * 4 + 1]
        rgb[pixel * 3 + 2] = rgba[pixel * 4 + 2]
    }
    guard let provider = CGDataProvider(data: Data(rgb) as CFData),
          let opaque = CGImage(width: image.width, height: image.height, bitsPerComponent: 8,
            bitsPerPixel: 24, bytesPerRow: image.width * 3, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw ExportError.image }
    CGImageDestinationAddImage(destination, opaque, nil)
    guard CGImageDestinationFinalize(destination) else { throw ExportError.write }
}

do {
    guard CommandLine.arguments.count == 3 else { throw ExportError.arguments }
    try exportScreenshot(input: URL(fileURLWithPath: CommandLine.arguments[1]), output: URL(fileURLWithPath: CommandLine.arguments[2]))
} catch {
    fputs("Could not export an opaque native screenshot: \(error)\n", stderr)
    exit(1)
}
