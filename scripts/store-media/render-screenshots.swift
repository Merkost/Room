import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Renders the Mac App Store screenshots from window captures and `shots.json`.
// Black and white only: one short headline, the app as large as it can be, and no decoration.
// The colour on screen is the app's own. No gradients.

private let canvas = CGSize(width: 2_880, height: 1_800)
private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

private struct RenderInputError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private struct Shot: Decodable {
    let name: String
    let capture: String
    /// A few words, one line.
    let headline: String
    /// One quieter line under it.
    let sub: String?
    /// `black` puts a light window on black; `white` a dark window on white.
    let tone: Tone
    let layout: Layout?
    /// x, y, width, height as fractions of the capture after its transparent padding is trimmed; y runs down.
    let crop: [Double]?
    /// Width of the window on the canvas, in pixels.
    let width: Double?
    /// The mark above the headline, for the first frame.
    let mark: Bool?
}

private enum Tone: String, Decodable { case black, white }

/// `top`: headline above a window that runs off the bottom. `beside`: headline left, a small panel right.
private enum Layout: String, Decodable { case top, beside }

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

private func line(_ text: String, size: CGFloat, weight: NSFont.Weight, tracking: CGFloat, color: CGColor) -> CTLine {
    CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): NSFont.systemFont(ofSize: size, weight: weight) as CTFont,
        .kern: size * tracking,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
    ]))
}

private func width(of line: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) }

/// `baseline` runs down from the top of the canvas.
private func draw(_ text: CTLine, x: CGFloat, baseline: CGFloat, in context: CGContext) {
    context.textMatrix = .identity
    context.textPosition = CGPoint(x: x, y: canvas.height - baseline)
    CTLineDraw(text, context)
}

/// Canvas rect from a top-down rect.
private func flip(_ rect: CGRect) -> CGRect {
    CGRect(x: rect.minX, y: canvas.height - rect.maxY, width: rect.width, height: rect.height)
}

// MARK: - The mark (Resources/RoomMark.svg, 64-unit box)

private let markPath: CGPath = {
    // Absolute M, H, V, C and Z only, as in the canonical file.
    let d = "M22 12H42C47.5 12 52 16.5 52 22V28.5C52 30.975 49.975 33 47.5 33H39C35.7 33 33 35.7 33 39V47.5C33 49.975 30.975 52 28.5 52H22C16.5 52 12 47.5 12 42V22C12 16.5 16.5 12 22 12ZM42 37H47C49.75 37 52 39.25 52 42V47C52 49.75 49.75 52 47 52H42C39.25 52 37 49.75 37 47V42C37 39.25 39.25 37 42 37Z"
    let path = CGMutablePath()
    var tokens: [String] = []
    var number = ""
    for ch in d {
        if ch.isLetter { if !number.isEmpty { tokens.append(number); number = "" }; tokens.append(String(ch)) }
        else if ch == " " || ch == "," { if !number.isEmpty { tokens.append(number); number = "" } }
        else { number.append(ch) }
    }
    if !number.isEmpty { tokens.append(number) }
    var i = 0, point = CGPoint.zero
    func next() -> CGFloat { defer { i += 1 }; return CGFloat(Double(tokens[i])!) }
    while i < tokens.count {
        let command = tokens[i]; i += 1
        switch command {
        case "M": point = CGPoint(x: next(), y: next()); path.move(to: point)
        case "H": point.x = next(); path.addLine(to: point)
        case "V": point.y = next(); path.addLine(to: point)
        case "C":
            let c1 = CGPoint(x: next(), y: next()), c2 = CGPoint(x: next(), y: next())
            point = CGPoint(x: next(), y: next()); path.addCurve(to: point, control1: c1, control2: c2)
        case "Z": path.closeSubpath()
        default: break
        }
    }
    return path
}()

/// The mark at `size` pixels for its 40-unit body, top-left of that body at `origin` (top-down canvas pixels).
private func drawMark(size: CGFloat, origin: CGPoint, color: CGColor, in context: CGContext) {
    let unit = size / 40
    context.saveGState()
    context.translateBy(x: origin.x - 12 * unit, y: canvas.height - origin.y + 12 * unit)
    context.scaleBy(x: unit, y: -unit)
    context.addPath(markPath)
    context.setFillColor(color)
    context.fillPath()
    context.restoreGState()
}

// MARK: - Render

/// The window with a soft shadow and a hairline edge, so it holds its shape on black and on white.
private func drawWindow(_ image: CGImage, frame: CGRect, radius: CGFloat, tone: Tone, in context: CGContext) {
    let target = flip(frame)
    let shape = CGPath(roundedRect: target, cornerWidth: radius, cornerHeight: radius, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -30), blur: 90,
                      color: color(0, alpha: tone == .white ? 0.22 : 0.6))
    context.addPath(shape); context.setFillColor(color(tone == .white ? 0x1B1B1B : 0xF4F5F6)); context.fillPath()
    context.restoreGState()
    context.saveGState()
    context.addPath(shape); context.clip()
    context.draw(image, in: target)
    context.restoreGState()
    context.addPath(CGPath(roundedRect: target.insetBy(dx: 1, dy: 1), cornerWidth: radius - 1, cornerHeight: radius - 1, transform: nil))
    context.setStrokeColor(tone == .white ? color(0, alpha: 0.10) : color(0xFFFFFF, alpha: 0.14))
    context.setLineWidth(2); context.strokePath()
}

private func render(_ shot: Shot, image: CGImage, to destination: URL) throws {
    guard let context = CGContext(data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
        throw CocoaError(.coderInvalidValue)
    }
    context.interpolationQuality = .high
    let ink = color(shot.tone == .black ? 0xF5F5F7 : 0x0A0A0A)
    let quiet = color(shot.tone == .black ? 0xF5F5F7 : 0x0A0A0A, alpha: 0.52)
    context.setFillColor(color(shot.tone == .black ? 0x000000 : 0xF5F5F7))
    context.fill(CGRect(origin: .zero, size: canvas))

    var content = trimWindowPadding(image)
    if let fractions = shot.crop { content = try crop(content, fractions, shot) }

    let layout = shot.layout ?? .top
    let headline = line(shot.headline, size: layout == .top ? 156 : 168, weight: .bold, tracking: -0.028, color: ink)
    let sub = shot.sub.map { line($0, size: 56, weight: .regular, tracking: -0.006, color: quiet) }
    let limit: CGFloat = layout == .top ? 2_640 : 1_300
    guard width(of: headline) <= limit, sub.map({ width(of: $0) <= limit }) ?? true else {
        throw RenderInputError("Text is too wide in \(shot.name).")
    }

    let frame: CGRect
    switch layout {
    case .top:
        var baseline: CGFloat = 224
        if shot.mark == true {
            drawMark(size: 112, origin: CGPoint(x: canvas.width / 2 - 56, y: 96), color: ink, in: context)
            baseline = 400
        }
        draw(headline, x: (canvas.width - width(of: headline)) / 2, baseline: baseline, in: context)
        if let sub { draw(sub, x: (canvas.width - width(of: sub)) / 2, baseline: baseline + 108, in: context) }
        let top = baseline + (sub == nil ? 100 : 200)
        let wide = CGFloat(shot.width ?? 2_480)
        let tall = wide * CGFloat(content.height) / CGFloat(content.width)
        // A window too short to run off the bottom sits in the middle of the space left.
        let y = top + tall < canvas.height ? top + (canvas.height - top - tall) / 2 - 24 : top
        frame = CGRect(x: (canvas.width - wide) / 2, y: y, width: wide, height: tall).integral
    case .beside:
        let lead: CGFloat = 200
        draw(headline, x: lead, baseline: sub == nil ? 955 : 885, in: context)
        if let sub { draw(sub, x: lead, baseline: 1_000, in: context) }
        var wide = CGFloat(shot.width ?? 1_100)
        var tall = wide * CGFloat(content.height) / CGFloat(content.width)
        if tall > 1_560 { wide *= 1_560 / tall; tall = 1_560 }
        frame = CGRect(x: 2_140 - wide / 2, y: (canvas.height - tall) / 2, width: wide, height: tall).integral
    }
    // The window's own corner is 26 pt, captured at twice that.
    let radius = max(36, 52 * frame.width / CGFloat(content.width))
    drawWindow(content, frame: frame, radius: radius, tone: shot.tone, in: context)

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
    for (shot, image) in inputs {
        let url = output.appendingPathComponent(shot.name + ".png")
        try render(shot, image: image, to: url)
        print("\(url.lastPathComponent) — 2880 × 1800")
    }
}

do {
    try run()
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
