import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Renders the Mac App Store screenshots from window captures and `shots.json`.
// Flat colour only, in Room's own palette: one field per shot, a bold headline with one accent phrase,
// the app window, magnified callouts of the detail that matters, and badges. No gradients.

private let canvas = CGSize(width: 2_880, height: 1_800)
private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

private struct RenderInputError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private struct Shot: Decodable {
    let name: String
    let capture: String
    /// Small caps line above the headline: the feature, in the words people search for.
    let eyebrow: String?
    /// Up to three lines, split with "\n". Text in [brackets] takes the accent colour.
    let headline: String
    /// Field and accent as sRGB hex, such as "2F6673".
    let field: String
    let accent: String
    let layout: Layout?
    /// x, y, width, height as fractions of the capture after its transparent padding is trimmed; y runs down.
    let crop: [Double]?
    /// Largest scale for the window; small panels such as the menu bar's stay sharp below 1.5.
    let maxScale: Double?
    let callouts: [Callout]?
    let badges: [Badge]?
    /// `marker`: the accent phrase sits on a flat block of the accent colour, in the field's colour. For bright fields.
    let accentStyle: String?
}

/// A magnified piece of the window, floating over it.
private struct Callout: Decodable {
    /// Fractions of the placed (cropped) capture.
    let crop: [Double]
    /// Size relative to how large that piece is in the placed window.
    let zoom: Double
    /// Centre on the canvas in pixels, y runs down.
    let centre: [Double]
}

private struct Badge: Decodable {
    let text: String
}

private enum Layout: String, Decodable { case below, beside }

private func hex(_ string: String, alpha: CGFloat = 1) throws -> CGColor {
    guard string.count == 6, let value = Int(string, radix: 16) else { throw RenderInputError("Bad colour \(string).") }
    return CGColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                   blue: CGFloat(value & 255) / 255, alpha: alpha)
}

private func luminance(_ color: CGColor) -> CGFloat {
    let c = color.components ?? [0, 0, 0]
    func lin(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    return 0.2126 * lin(c[0]) + 0.7152 * lin(c[1]) + 0.0722 * lin(c[2])
}

/// The same hue, a step lighter (dark fields) or darker (light fields): the flat motif behind the window.
private func step(_ color: CGColor, by amount: CGFloat) -> CGColor {
    let c = color.components ?? [0, 0, 0]
    let mix: (CGFloat) -> CGFloat = amount > 0 ? { $0 + (1 - $0) * amount } : { $0 * (1 + amount) }
    return CGColor(srgbRed: mix(c[0]), green: mix(c[1]), blue: mix(c[2]), alpha: 1)
}

private let graphite = CGColor(srgbRed: 0x15 / 255, green: 0x18 / 255, blue: 0x1A / 255, alpha: 1)
private let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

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

private func font(_ size: CGFloat, _ weight: NSFont.Weight) -> CTFont { NSFont.systemFont(ofSize: size, weight: weight) as CTFont }

private struct RichLine {
    let line: CTLine
    /// UTF-16 ranges of the accent phrase.
    let accents: [NSRange]
    let size: CGFloat
}

/// One headline line; [bracketed] text takes `accentText`.
private func richLine(_ text: String, size: CGFloat, color: CGColor, accentText: CGColor, marker: Bool = false) -> RichLine {
    let result = NSMutableAttributedString()
    var ranges: [NSRange] = []
    for part in text.split(separator: "[", omittingEmptySubsequences: false).enumerated().flatMap({ index, chunk -> [(String, Bool)] in
        let pieces = chunk.split(separator: "]", omittingEmptySubsequences: false).map(String.init)
        if index == 0 { return [(pieces.joined(), false)] }
        return [(pieces[0], true)] + (pieces.count > 1 ? [(pieces.dropFirst().joined(separator: "]"), false)] : [])
    }) where !part.0.isEmpty {
        if part.1 { ranges.append(NSRange(location: result.length, length: (part.0 as NSString).length)) }
        result.append(NSAttributedString(string: part.0, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font(size, .bold),
            .kern: -size * 0.022,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): part.1 ? accentText : color
        ]))
    }
    if marker {
        // Room for the block: widen the space before the phrase and the end of the phrase by the block's padding.
        for range in ranges {
            if range.location > 0 { result.addAttribute(.kern, value: -size * 0.022 + size * 0.16, range: NSRange(location: range.location - 1, length: 1)) }
            result.addAttribute(.kern, value: -size * 0.022 + size * 0.16, range: NSRange(location: range.location + range.length - 1, length: 1))
        }
    }
    return RichLine(line: CTLineCreateWithAttributedString(result), accents: ranges, size: size)
}

/// Draws the line; with `marker`, each accent phrase first gets a flat block behind it.
private func draw(_ rich: RichLine, x: CGFloat, baseline: CGFloat, marker: CGColor?, in context: CGContext) {
    if let marker {
        for range in rich.accents {
            let start = CTLineGetOffsetForStringIndex(rich.line, range.location, nil)
            let end = CTLineGetOffsetForStringIndex(rich.line, range.location + range.length, nil)
            let pad = rich.size * 0.16
            let block = CGRect(x: x + start - pad, y: baseline - rich.size * 0.80, width: end - start + pad, height: rich.size * 1.04)
            context.addPath(CGPath(roundedRect: flip(block), cornerWidth: rich.size * 0.16, cornerHeight: rich.size * 0.16, transform: nil))
            context.setFillColor(marker); context.fillPath()
        }
    }
    draw(rich.line, x: x, baseline: baseline, in: context)
}

private func plainLine(_ text: String, font: CTFont, kern: CGFloat, color: CGColor) -> CTLine {
    CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font, .kern: kern,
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

private func fits(_ text: RichLine, _ limit: CGFloat, _ shot: Shot) throws -> RichLine {
    guard width(of: text.line) <= limit else { throw RenderInputError("Text is too wide in \(shot.name).") }
    return text
}

/// Canvas rect from a top-down rect.
private func flip(_ rect: CGRect) -> CGRect {
    CGRect(x: rect.minX, y: canvas.height - rect.maxY, width: rect.width, height: rect.height)
}

// MARK: - The pocket mark (Resources/RoomMark.svg, 64-unit box)

private let markPath: CGPath = {
    // Absolute M, H, V, C and Z only, as in the canonical file.
    let d = "M23 12H41C48.18 12 52 15.82 52 23V41C52 48.18 48.18 52 41 52H23C15.82 52 12 48.18 12 41V23C12 15.82 15.82 12 23 12ZM24 19H40C43.314 19 45 20.686 45 24V29C45 31.209 43.209 33 41 33H39C35.686 33 33 35.686 33 39V41C33 43.209 31.209 45 29 45H24C20.686 45 19 43.314 19 40V24C19 20.686 20.686 19 24 19Z"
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
    context.fillPath(using: .evenOdd)
    context.restoreGState()
}

// MARK: - Pieces

/// Draws `image` into a top-down `frame`, with the window's rounded corners when the capture has none.
private func drawWindow(_ image: CGImage, frame: CGRect, radius: CGFloat, shadow: CGColor, in context: CGContext) {
    let target = flip(frame)
    let shape = CGPath(roundedRect: target, cornerWidth: radius, cornerHeight: radius, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -24), blur: 64, color: shadow)
    if isOpaque(image) {
        context.addPath(shape); context.setFillColor(graphite); context.fillPath()
        context.restoreGState(); context.saveGState()
        context.addPath(shape); context.clip()
    }
    context.draw(image, in: target)
    context.restoreGState()
}

private func drawCallout(_ piece: CGImage, frame: CGRect, ring: CGColor, shadow: CGColor, in context: CGContext) {
    let target = flip(frame)
    let radius: CGFloat = 30
    let shape = CGPath(roundedRect: target, cornerWidth: radius, cornerHeight: radius, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -20), blur: 56, color: shadow)
    context.addPath(shape); context.setFillColor(graphite); context.fillPath()
    context.restoreGState()
    context.saveGState()
    context.addPath(shape); context.clip()
    context.interpolationQuality = .high
    context.draw(piece, in: target)
    context.restoreGState()
    context.saveGState()
    context.addPath(CGPath(roundedRect: target.insetBy(dx: 2.5, dy: 2.5), cornerWidth: radius - 2.5, cornerHeight: radius - 2.5, transform: nil))
    context.setStrokeColor(ring); context.setLineWidth(5); context.strokePath()
    context.restoreGState()
}

private let badgeHeight: CGFloat = 96

private func badgeText(_ badge: Badge, dark: Bool) -> CTLine {
    plainLine(badge.text, font: font(42, .semibold), kern: -0.3, color: dark ? white : graphite)
}

private func badgeWidth(_ badge: Badge) -> CGFloat { 22 + 56 + 20 + width(of: badgeText(badge, dark: false)) + 38 }

/// `origin` is the pill's top-left, top-down.
private func drawBadge(_ badge: Badge, origin: CGPoint, accent: CGColor, dark: Bool, shadow: CGColor, in context: CGContext) {
    let text = badgeText(badge, dark: dark)
    let height = badgeHeight, dot: CGFloat = 56, pad: CGFloat = 22
    let frame = CGRect(x: origin.x, y: origin.y, width: badgeWidth(badge), height: height)
    let pill = CGPath(roundedRect: flip(frame), cornerWidth: height / 2, cornerHeight: height / 2, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -14), blur: 36, color: shadow)
    context.addPath(pill); context.setFillColor(dark ? graphite : white); context.fillPath()
    context.restoreGState()
    // The check: an accent disc with a graphite tick.
    let disc = CGRect(x: frame.minX + pad, y: frame.midY - dot / 2, width: dot, height: dot)
    context.addEllipse(in: flip(disc)); context.setFillColor(accent); context.fillPath()
    let tick = CGMutablePath()
    let f = flip(disc)
    tick.move(to: CGPoint(x: f.minX + dot * 0.28, y: f.minY + dot * 0.50))
    tick.addLine(to: CGPoint(x: f.minX + dot * 0.44, y: f.minY + dot * 0.34))
    tick.addLine(to: CGPoint(x: f.minX + dot * 0.73, y: f.minY + dot * 0.66))
    context.saveGState()
    context.addPath(tick); context.setLineWidth(7.5); context.setLineCap(.round); context.setLineJoin(.round)
    context.setStrokeColor(luminance(accent) > 0.35 ? graphite : white); context.strokePath()
    context.restoreGState()
    draw(text, x: disc.maxX + 20, baseline: frame.midY + 15, in: context)
}

// MARK: - Render

private func render(_ shot: Shot, image: CGImage, to destination: URL) throws {
    guard let context = CGContext(data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
        throw CocoaError(.coderInvalidValue)
    }
    context.interpolationQuality = .high
    let field = try hex(shot.field), accent = try hex(shot.accent)
    let dark = luminance(field) < 0.3
    let title = dark ? white : graphite
    let shadow = CGColor(srgbRed: 0.03, green: 0.06, blue: 0.07, alpha: dark ? 0.5 : 0.28)
    context.setFillColor(field)
    context.fill(CGRect(origin: .zero, size: canvas))

    var content = trimWindowPadding(image)
    if let fractions = shot.crop { content = try crop(content, fractions, shot) }

    let headlines = shot.headline.components(separatedBy: "\n")
    let layout = shot.layout ?? .below
    let windowFrame: CGRect
    let marker: CGColor? = shot.accentStyle == "marker" ? accent : nil
    let accentText = marker == nil ? accent : field
    let eyebrowColor = marker != nil ? title : (dark ? accent : step(accent, by: -0.15))

    switch layout {
    case .below:
        var baseline: CGFloat = 150
        if let eyebrow = shot.eyebrow {
            let line = plainLine(eyebrow.uppercased(), font: font(40, .bold), kern: 6, color: eyebrowColor)
            draw(line, x: (canvas.width - width(of: line)) / 2, baseline: baseline, in: context)
            baseline += 150
        } else { baseline += 90 }
        for text in headlines {
            let line = try fits(richLine(text, size: 132, color: title, accentText: accentText, marker: marker != nil), 2_640, shot)
            draw(line, x: (canvas.width - width(of: line.line)) / 2, baseline: baseline, marker: marker, in: context)
            baseline += 150
        }
        if let badges = shot.badges, !badges.isEmpty {
            let gap: CGFloat = 28
            let total = badges.map(badgeWidth).reduce(0, +) + gap * CGFloat(badges.count - 1)
            var x = (canvas.width - total) / 2
            for badge in badges {
                drawBadge(badge, origin: CGPoint(x: x, y: baseline - 70), accent: accent, dark: !dark, shadow: shadow, in: context)
                x += badgeWidth(badge) + gap
            }
            baseline += badgeHeight + 36
        }
        let area = CGRect(x: 200, y: baseline - 40, width: 2_480, height: canvas.height - (baseline - 40) - 60)
        let scale = min(shot.maxScale ?? 1.2, area.width / CGFloat(content.width), area.height / CGFloat(content.height))
        let size = CGSize(width: CGFloat(content.width) * scale, height: CGFloat(content.height) * scale)
        windowFrame = CGRect(x: area.midX - size.width / 2, y: area.minY, width: size.width, height: size.height).integral
    case .beside:
        let lead: CGFloat = 190, column: CGFloat = 1_150
        let block = (shot.eyebrow == nil ? 0 : 110) + CGFloat(headlines.count) * 170
        var baseline = (canvas.height - block) / 2 + 120
        if let eyebrow = shot.eyebrow {
            draw(plainLine(eyebrow.uppercased(), font: font(40, .bold), kern: 6, color: eyebrowColor),
                 x: lead, baseline: baseline - 30, in: context)
            baseline += 110
        }
        for text in headlines {
            draw(try fits(richLine(text, size: 150, color: title, accentText: accentText, marker: marker != nil), column, shot), x: lead, baseline: baseline,
                 marker: marker, in: context)
            baseline += 170
        }
        let area = CGRect(x: 1_380, y: 100, width: 1_380, height: 1_600)
        let scale = min(shot.maxScale ?? 1.5, area.width / CGFloat(content.width), area.height / CGFloat(content.height))
        let size = CGSize(width: CGFloat(content.width) * scale, height: CGFloat(content.height) * scale)
        windowFrame = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height).integral
    }

    let windowScale = windowFrame.width / CGFloat(content.width)
    drawWindow(content, frame: windowFrame, radius: 52 * windowScale, shadow: shadow, in: context)

    for callout in shot.callouts ?? [] {
        let piece = try crop(content, callout.crop, shot)
        let s = windowScale * CGFloat(callout.zoom)
        let size = CGSize(width: CGFloat(piece.width) * s, height: CGFloat(piece.height) * s)
        guard callout.centre.count == 2 else { throw RenderInputError("Callout needs centre: [x, y] in \(shot.name).") }
        let frame = CGRect(x: callout.centre[0] - size.width / 2, y: callout.centre[1] - size.height / 2,
                           width: size.width, height: size.height).integral
        drawCallout(piece, frame: frame, ring: white, shadow: shadow, in: context)
    }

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
