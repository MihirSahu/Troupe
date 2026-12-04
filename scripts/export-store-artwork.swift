import AppKit
import ImageIO
import UniformTypeIdentifiers

// Local production layout only. Actual UI pixels come from capture-screenshots.sh;
// the approved icon is placed verbatim, and all lettering uses native typography.
struct Copy: Decodable { let headline: String; let subtitle: String }
struct Creative: Decodable { let file: String; let width: Int; let height: Int }
struct Specification: Decodable {
    let product: String
    let icon: String
    let background: String
    let creatives: [Creative]
    let screens: [String: Copy]
}
struct Capture: Codable {
    let device: String
    let profile: String
    let screen: String
    let title: String
    var file: String
    let width: Int
    let height: Int
}
struct Gallery: Codable {
    let product: String
    let runtime: String
    let fictional_data: Bool
    let screenshots: [Capture]
}
enum ArtworkError: Error { case arguments, invalidInput(String), image, write }

func load(_ url: URL) throws -> CGImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ArtworkError.image }
    return image
}

struct Canvas {
    let width: CGFloat
    let height: CGFloat
    let context: CGContext

    init(width: Int, height: Int) throws {
        self.width = CGFloat(width)
        self.height = CGFloat(height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ArtworkError.image }
        self.context = context
        context.interpolationQuality = .high
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }

    func rect(x: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: x, y: self.height - top - height, width: width, height: height)
    }

    func draw(_ image: CGImage, in rect: CGRect, radius: CGFloat = 0) {
        context.saveGState()
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.clip()
        context.draw(image, in: rect)
        context.restoreGState()
    }

    func background(_ image: CGImage) {
        let scale = max(width / CGFloat(image.width), height / CGFloat(image.height))
        let w = CGFloat(image.width) * scale
        let h = CGFloat(image.height) * scale
        draw(image, in: CGRect(x: (width - w) / 2, y: (height - h) / 2, width: w, height: h))
    }

    func text(_ text: String, top: CGFloat, size: CGFloat, weight: NSFont.Weight = .heavy,
              color: NSColor = NSColor(srgbRed: 0.98, green: 0.97, blue: 0.94, alpha: 1)) {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byClipping
        paragraph.lineSpacing = size * 0.02
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph, .kern: -size * 0.022
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let bounds = string.boundingRect(with: NSSize(width: width * 0.94, height: height),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        string.draw(with: rect(x: width * 0.03, top: top, width: width * 0.94, height: ceil(bounds.height) + 2),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
        NSGraphicsContext.restoreGraphicsState()
    }

    func write(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw ArtworkError.invalidInput("output exists: \(url.path)") }
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ArtworkError.image
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ArtworkError.write }
    }
}

func creative(width: Int, height: Int, background: CGImage, icon: CGImage, name: String) throws -> Canvas {
    let canvas = try Canvas(width: width, height: height)
    canvas.background(background)
    let edge = min(canvas.height * 0.44, canvas.width * 0.30, 1050)
    let fontSize = edge * 0.28
    let gap = edge * 0.10
    let lockupHeight = edge + gap + fontSize * 1.25
    let top = (canvas.height - lockupHeight) / 2
    canvas.draw(icon, in: canvas.rect(x: (canvas.width - edge) / 2, top: top, width: edge, height: edge), radius: edge * 0.22)
    canvas.text(name, top: top + edge + gap, size: fontSize)
    return canvas
}

func poster(capture: Capture, copy: Copy, source: CGImage, background: CGImage, icon: CGImage) throws -> Canvas {
    let canvas = try Canvas(width: capture.width, height: capture.height)
    canvas.background(background)
    let tablet = capture.profile == "ipad"
    let scale = canvas.width / (tablet ? 2064 : 1206)
    let brandTop = (tablet ? 78.0 : 72.0) * scale
    let brandEdge = 60 * scale
    canvas.draw(icon, in: canvas.rect(x: canvas.width / 2 - 155 * scale, top: brandTop,
        width: brandEdge, height: brandEdge), radius: brandEdge * 0.22)
    // Center the label in the space next to the small tile.
    canvas.context.saveGState()
    canvas.context.translateBy(x: 42 * scale, y: 0)
    canvas.text("Troupe", top: brandTop - 3 * scale, size: 53 * scale, weight: .bold)
    canvas.context.restoreGState()
    canvas.text(copy.headline, top: 190 * scale, size: (tablet ? 116 : 92) * scale)
    canvas.text(copy.subtitle, top: (tablet ? 490 : 435) * scale, size: (tablet ? 38 : 33) * scale,
        weight: .regular, color: NSColor(srgbRed: 0.73, green: 0.81, blue: 0.84, alpha: 1))
    let imageTop = (tablet ? 620.0 : 550.0) * scale
    let availableHeight = canvas.height - imageTop - 65 * scale
    let fit = min(availableHeight / CGFloat(source.height), canvas.width * 0.84 / CGFloat(source.width))
    let w = CGFloat(source.width) * fit
    let h = CGFloat(source.height) * fit
    let imageRect = canvas.rect(x: (canvas.width - w) / 2, top: imageTop, width: w, height: h)
    canvas.draw(source, in: imageRect, radius: (tablet ? 22 : 36) * scale)
    return canvas
}

func run() throws {
    guard CommandLine.arguments.count == 4 else { throw ArtworkError.arguments }
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL
    let captures = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
    let output = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
    guard !FileManager.default.fileExists(atPath: output.path),
          !output.path.hasPrefix(captures.path + "/"), !captures.path.hasPrefix(output.path + "/") else {
        throw ArtworkError.invalidInput("use a fresh output directory separate from the captures")
    }
    let branding = root.appendingPathComponent("Branding/AppStoreAssets/Midnight")
    let specification = try JSONDecoder().decode(Specification.self, from: Data(contentsOf: branding.appendingPathComponent("artwork.json")))
    let gallery = try JSONDecoder().decode(Gallery.self, from: Data(contentsOf: captures.appendingPathComponent("manifest.json")))
    let profiles = ["iphone", "iphone-large", "ipad"]
    let expected = Set(profiles.flatMap { profile in specification.screens.keys.map { "\(profile)/\($0)" } })
    guard gallery.product == specification.product, gallery.fictional_data,
          gallery.screenshots.count == 18,
          Set(gallery.screenshots.map { "\($0.profile)/\($0.screen)" }) == expected else {
        throw ArtworkError.invalidInput("expected all 18 fictional native captures")
    }
    // Validate every source before writing artwork. Lexical traversal checks
    // alone do not stop a screenshot symlink from reading outside the capture.
    var sourcePaths = Set<String>()
    var outputPaths = Set<String>()
    let inputs: [(capture: Capture, source: URL)] = try gallery.screenshots.map { capture in
        let relative = capture.file
        let source = captures.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.contains("\\"),
              !relative.split(separator: "/").contains(".."),
              source.path.hasPrefix(captures.path + "/"),
              ["png", "jpg", "jpeg"].contains(source.pathExtension.lowercased()) else {
            throw ArtworkError.invalidInput("screenshots must be PNG or JPEG files inside the capture directory")
        }
        var exported = capture
        // The renderer always encodes PNG, including when capture used JPEG.
        // Keep the output extension and the public manifest in sync.
        let normalized = relative.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
        exported.file = (normalized as NSString).deletingPathExtension + ".png"
        guard sourcePaths.insert(source.path).inserted, outputPaths.insert(exported.file).inserted else {
            throw ArtworkError.invalidInput("duplicate screenshot source or PNG output path")
        }
        return (exported, source)
    }
    let exportedGallery = Gallery(product: gallery.product, runtime: gallery.runtime,
        fictional_data: gallery.fictional_data, screenshots: inputs.map { $0.capture })
    let background = try load(branding.appendingPathComponent(specification.background))
    let icon = try load(root.appendingPathComponent(specification.icon))
    for item in specification.creatives {
        try creative(width: item.width, height: item.height, background: background, icon: icon,
            name: specification.product).write(output.appendingPathComponent("creative/\(item.file)"))
    }
    try creative(width: 1536, height: 659, background: background, icon: icon,
        name: specification.product).write(output.appendingPathComponent("previews/header.png"))
    for input in inputs {
        let capture = input.capture
        let relative = capture.file
        guard let copy = specification.screens[capture.screen] else { throw ArtworkError.invalidInput("missing screenshot copy") }
        let source = try load(input.source)
        guard source.width == capture.width, source.height == capture.height else { throw ArtworkError.image }
        try poster(capture: capture, copy: copy, source: source, background: background, icon: icon)
            .write(output.appendingPathComponent(relative))
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try (encoder.encode(exportedGallery) + Data("\n".utf8)).write(to: output.appendingPathComponent("manifest.json"))
    for profile in profiles {
        let rows = exportedGallery.screenshots.filter { $0.profile == profile }
        let sheet = try Canvas(width: 1440, height: profile == "ipad" ? 1440 : 2330)
        for (index, row) in rows.enumerated() {
            let image = try load(output.appendingPathComponent(row.file))
            let w: CGFloat = 450
            let h = w * CGFloat(image.height) / CGFloat(image.width)
            sheet.draw(image, in: sheet.rect(x: CGFloat(index % 3) * 480 + 15,
                top: CGFloat(index / 3) * (h + 35) + 15, width: w, height: h))
        }
        try sheet.write(output.appendingPathComponent("previews/\(profile).png"))
    }
    print("Exported 3 creative assets, 18 screenshot layouts, and 4 previews: \(output.path)")
}

do { try run() }
catch {
    fputs("Artwork export failed: \(error)\nUsage: export-store-artwork APP_ROOT CAPTURES NEW_OUTPUT\n", stderr)
    exit(1)
}
