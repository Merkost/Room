import AppKit
import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Renders the Mac App Store screenshots from window captures and `shots.json`.
// Black and white only. The first frame leans its window back to catch the eye; every other frame is flat and
// arranges its words and its picture differently. The colour on screen is the app's own. No badges or callouts.

private let canvas = CGSize(width: 2_880, height: 1_800)
private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
/// How far each top corner of a leaning window moves in, as a share of its width.
private let lean: CGFloat = 0.06
/// The share of its height that a leaning window keeps.
private let foreshortening: CGFloat = 0.94
/// A leaning window is drawn at twice its size and then brought down, so that small text stays sharp.
private let supersampling: CGFloat = 2

private struct RenderInputError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private struct Shot: Decodable {
    let name: String
    let capture: String
    /// `black` puts a light window on black; `white` a dark window on white.
    let tone: Tone
    /// x, y, width, height as fractions of the capture after its transparent padding is trimmed; y runs down.
    let crop: [Double]?
    let window: Placement
    let text: TextBlock
}

/// Where the picture goes, in canvas pixels measured from the top left. It may run off any edge.
private struct Placement: Decodable {
    let x: Double
    let y: Double
    let width: Double
    /// Leans the window back, as if seen from below.
    let lean: Bool?
}

private struct TextBlock: Decodable {
    let align: Alignment
    /// The edge or centre the lines align to.
    let x: Double
    /// The top of the first line.
    let y: Double
    let lines: [Line]
}

private struct Line: Decodable {
    /// Words in [square brackets] are bright and the rest grey.
    let text: String
    let size: Double
    /// Extra space above this line.
    let gap: Double?
}

private enum Tone: String, Decodable { case black, white }

private enum Alignment: String, Decodable { case left, center, right }

private func color(_ value: Int, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
            blue: CGFloat(value & 255) / 255, alpha: alpha)
}

private func loadImage(at url: URL) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

private func isOpaque(_ image: CGImage) -> Bool {
    switch image.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast: return true
    default:
        guard let pixels = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                     bytesPerRow: image.width * 4, space: colorSpace,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = pixels.data else { return false }
        pixels.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        // A native window capture has clear corners.
        return data.assumingMemoryBound(to: UInt8.self)[3] > 250
    }
}

/// Trim only transparent padding around the capture. Preserve the native window and its corners.
private func trimWindowPadding(_ image: CGImage) -> CGImage {
    guard !isOpaque(image) else { return image }
    let width = image.width, height = image.height
    guard let pixels = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                 bytesPerRow: width * 4, space: colorSpace,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let data = pixels.data else { return image }
    pixels.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let bytes = data.assumingMemoryBound(to: UInt8.self)
    var minX = width, minY = height, maxX = 0, maxY = 0
    for y in 0..<height {
        let line = bytes.advanced(by: y * pixels.bytesPerRow)
        for x in 0..<width where line[x * 4 + 3] > 192 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
    }
    guard maxX > minX, maxY > minY else { return image }
    return image.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)) ?? image
}

private func crop(_ image: CGImage, _ fractions: [Double], _ shot: Shot) throws -> CGImage {
    guard fractions.count == 4, fractions.allSatisfy({ (0...1).contains($0) }),
          let cropped = image.cropping(to: CGRect(
            x: fractions[0] * Double(image.width), y: fractions[1] * Double(image.height),
            width: fractions[2] * Double(image.width), height: fractions[3] * Double(image.height)).integral) else {
        throw RenderInputError("Invalid crop for \(shot.name).")
    }
    return cropped
}

// MARK: - Type

private func attributed(_ text: String, size: CGFloat, bright: CGColor, quiet: CGColor) -> CTLine {
    // Large lines are set heavy and tight; a small line under them stays easy to read.
    let large = size >= 90
    let font = NSFont.systemFont(ofSize: size, weight: large ? .heavy : .medium) as CTFont
    let result = NSMutableAttributedString()
    var isBright = false
    for part in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "[" || $0 == "]" }) {
        result.append(NSAttributedString(string: String(part), attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            .kern: size * (large ? -0.042 : -0.01),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): isBright ? bright : quiet
        ]))
        isBright.toggle()
    }
    return CTLineCreateWithAttributedString(result)
}

private func drawText(_ block: TextBlock, tone: Tone, name: String, in context: CGContext) throws {
    let bright = color(tone == .black ? 0xFFFFFF : 0x050505)
    let quiet = color(tone == .black ? 0x76767C : 0xA2A2A8)
    var baseline = CGFloat(block.y)
    for (index, line) in block.lines.enumerated() {
        let size = CGFloat(line.size)
        baseline += size * (index == 0 ? 0.92 : 1.04) + CGFloat(line.gap ?? 0)
        let set = attributed(line.text, size: size, bright: bright, quiet: quiet)
        let width = CGFloat(CTLineGetTypographicBounds(set, nil, nil, nil))
        let left: CGFloat = switch block.align {
        case .left: CGFloat(block.x)
        case .center: CGFloat(block.x) - width / 2
        case .right: CGFloat(block.x) - width
        }
        guard left >= 80, left + width <= canvas.width - 80, baseline <= canvas.height - 60 else {
            throw RenderInputError("Text runs out of the frame in \(name).")
        }
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: left, y: canvas.height - baseline)
        CTLineDraw(set, context)
    }
}

// MARK: - Render

private func drawBackground(_ tone: Tone, behind frame: CGRect, in context: CGContext) {
    context.setFillColor(color(tone == .black ? 0x000000 : 0xFFFFFF))
    context.fill(CGRect(origin: .zero, size: canvas))
    // A soft pool of light behind the picture, so it does not float on a flat sheet.
    let light = tone == .black ? color(0xFFFFFF, alpha: 0.17) : color(0, alpha: 0.075)
    guard let gradient = CGGradient(colorsSpace: colorSpace, colors: [light, light.copy(alpha: 0)!] as CFArray,
                                    locations: [0, 1]) else { return }
    let centre = CGPoint(x: min(max(frame.midX, 0), canvas.width),
                         y: canvas.height - min(max(frame.midY, 0), canvas.height))
    context.drawRadialGradient(gradient, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: 1_750,
                               options: [])
}

/// The picture with rounded corners and a hairline edge, so it holds its shape on black and on white.
private func panel(_ image: CGImage, size: CGSize, radius: CGFloat, edge: CGFloat, tone: Tone) throws -> CGImage {
    guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw CocoaError(.coderInvalidValue)
    }
    context.interpolationQuality = .high
    let bounds = CGRect(origin: .zero, size: size)
    context.saveGState()
    context.addPath(CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
    context.clip()
    context.draw(image, in: bounds)
    context.restoreGState()
    context.addPath(CGPath(roundedRect: bounds.insetBy(dx: edge / 2, dy: edge / 2), cornerWidth: radius - edge / 2,
                           cornerHeight: radius - edge / 2, transform: nil))
    context.setStrokeColor(tone == .white ? color(0, alpha: 0.14) : color(0xFFFFFF, alpha: 0.22))
    context.setLineWidth(edge)
    context.strokePath()
    guard let image = context.makeImage() else { throw CocoaError(.coderInvalidValue) }
    return image
}

/// The far edge is narrower and the height a little shorter. Returns the picture and where it lands
/// relative to the bottom left of the leaning shape.
private func leaningBack(_ flat: CGImage, renderer: CIContext) throws -> (image: CGImage, extent: CGRect, height: CGFloat) {
    let width = CGFloat(flat.width)
    let inset = width * lean
    let height = CGFloat(flat.height) * foreshortening
    guard let filter = CIFilter(name: "CIPerspectiveTransform") else { throw CocoaError(.featureUnsupported) }
    filter.setValue(CIImage(cgImage: flat), forKey: kCIInputImageKey)
    filter.setValue(CIVector(x: inset, y: height), forKey: "inputTopLeft")
    filter.setValue(CIVector(x: width - inset, y: height), forKey: "inputTopRight")
    filter.setValue(CIVector(x: -inset * 0.35, y: 0), forKey: "inputBottomLeft")
    filter.setValue(CIVector(x: width + inset * 0.35, y: 0), forKey: "inputBottomRight")
    guard let output = filter.outputImage,
          let image = renderer.createCGImage(output, from: output.extent.integral, format: .RGBA8,
                                             colorSpace: colorSpace) else {
        throw CocoaError(.coderInvalidValue)
    }
    return (image, output.extent.integral, height)
}

/// `frame` is the picture before any lean, measured down from the top of the canvas.
private func drawPicture(_ content: CGImage, frame: CGRect, leans: Bool, tone: Tone, renderer: CIContext,
                         in context: CGContext) throws {
    let scale = leans ? supersampling : 1
    let size = CGSize(width: (frame.width * scale).rounded(), height: (frame.height * scale).rounded())
    // The window's own corner is 26 pt, captured at twice that.
    let radius = max(44, 52 * frame.width / CGFloat(content.width)) * scale
    var picture = try panel(content, size: size, radius: radius, edge: 3 * scale, tone: tone)
    var target = CGRect(x: frame.minX, y: canvas.height - frame.maxY, width: frame.width, height: frame.height)
    if leans {
        let leaning = try leaningBack(picture, renderer: renderer)
        picture = leaning.image
        target = CGRect(x: frame.minX + leaning.extent.minX / scale,
                        y: canvas.height - frame.minY - leaning.height / scale + leaning.extent.minY / scale,
                        width: leaning.extent.width / scale, height: leaning.extent.height / scale)
    }
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -50), blur: 150,
                      color: color(0, alpha: tone == .white ? 0.30 : 0.85))
    context.draw(picture, in: target)
    context.restoreGState()
}

private func render(_ shot: Shot, image: CGImage, renderer: CIContext, to destination: URL) throws {
    guard (200...3_600).contains(shot.window.width) else { throw RenderInputError("Invalid width for \(shot.name).") }
    guard let context = CGContext(data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
        throw CocoaError(.coderInvalidValue)
    }
    context.interpolationQuality = .high

    var content = trimWindowPadding(image)
    if let fractions = shot.crop { content = try crop(content, fractions, shot) }
    let wide = CGFloat(shot.window.width)
    let tall = wide * CGFloat(content.height) / CGFloat(content.width)
    let frame = CGRect(x: CGFloat(shot.window.x), y: CGFloat(shot.window.y), width: wide, height: tall).integral

    drawBackground(shot.tone, behind: frame, in: context)
    try drawPicture(content, frame: frame, leans: shot.window.lean == true, tone: shot.tone, renderer: renderer,
                    in: context)
    try drawText(shot.text, tone: shot.tone, name: shot.name, in: context)

    guard let flattened = context.makeImage(),
          let writer = CGImageDestinationCreateWithURL(destination as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    let properties = [kCGImagePropertyDPIWidth: 72, kCGImagePropertyDPIHeight: 72] as CFDictionary
    CGImageDestinationAddImage(writer, flattened, properties)
    guard CGImageDestinationFinalize(writer) else { throw CocoaError(.fileWriteUnknown) }
}

private func run() throws {
    let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let arguments = Array(CommandLine.arguments.dropFirst())
    let usage = "Usage: swift scripts/store-media/render-screenshots.swift <capture-directory> <output-directory> [manifest.json]"
    if arguments == ["--help"] { print(usage); return }
    guard (2...3).contains(arguments.count) else { throw RenderInputError(usage) }
    let captures = URL(fileURLWithPath: arguments[0], isDirectory: true)
    let output = URL(fileURLWithPath: arguments[1], isDirectory: true)
    let manifest = arguments.count == 3 ? URL(fileURLWithPath: arguments[2]) : here.appendingPathComponent("shots.json")
    let shots = try JSONDecoder().decode([Shot].self, from: Data(contentsOf: manifest))
    guard !shots.isEmpty, shots.count <= 10 else { throw RenderInputError("The manifest needs one to ten screenshots.") }
    let names = shots.map(\.name)
    let filenames = names + shots.map(\.capture)
    guard Set(names).count == names.count,
          filenames.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }) else {
        throw RenderInputError("Screenshot manifest needs unique output names and plain filenames.")
    }
    let inputs = try shots.map { shot in
        guard let image = loadImage(at: captures.appendingPathComponent(shot.capture)) else {
            throw RenderInputError("Missing or unreadable screenshot capture: \(shot.capture)")
        }
        return (shot, image)
    }
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let renderer = CIContext(options: [.workingColorSpace: colorSpace])
    for (shot, image) in inputs {
        let url = output.appendingPathComponent(shot.name + ".png")
        try render(shot, image: image, renderer: renderer, to: url)
        print("\(url.lastPathComponent) — 2880 × 1800")
    }
}

do {
    try run()
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
