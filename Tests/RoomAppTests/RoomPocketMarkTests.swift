import AppKit
import Testing
@testable import RoomApp

@Suite("Pocket mark rasterisation") @MainActor
struct RoomPocketMarkTests {
    @Test func fillGrowsTheOpaqueMark() throws {
        let hollow = try alpha(fill: 0)
        let half = try alpha(fill: 0.5)
        let full = try alpha(fill: 1)
        let hollowOpaque = count(hollow) { $0 > 0.96 }
        let halfOpaque = count(half) { $0 > 0.96 }
        let fullOpaque = count(full) { $0 > 0.96 }
        #expect(hollowOpaque < halfOpaque && halfOpaque < fullOpaque)
    }

    @Test func fullPocketLeavesNoSeam() throws {
        let full = try alpha(fill: 1)
        #expect(pocketPixels().count > 100)
        #expect(pocketPixels().allSatisfy { full[$0.y][$0.x] > 0.96 })
    }

    @Test func fullPocketCoversTheWholeBody() throws {
        let full = try alpha(fill: 1)
        #expect(count(full) { $0 > 0.96 } > 520)
    }

    @Test func hollowMarkHasThePocketCutOut() throws {
        let hollow = try alpha(fill: 0)
        #expect(count(hollow) { $0 > 0.96 } < 400)
    }

    @Test func halfPocketFillsFromTheBottomUp() throws {
        // At 32 px: row 9 / column 18 sits in the pocket's upper arm, row 22 / column 9 in its lower arm.
        // Half full keeps the lower arm solid and erases the upper one; hollow erases both; full keeps both.
        let hollow = try alpha(fill: 0), half = try alpha(fill: 0.5), full = try alpha(fill: 1)
        #expect(hollow[9][18] < 0.05 && hollow[22][9] < 0.05)
        #expect(half[9][18] < 0.05 && half[22][9] > 0.96)
        #expect(full[9][18] > 0.96 && full[22][9] > 0.96)
    }

    @Test func halfPocketHasACleanFillLine() throws {
        let half = try alpha(fill: 0.5)
        #expect(pocketPixels().filter { half[$0.y][$0.x] > 0.04 && half[$0.y][$0.x] < 0.96 }.count <= 6)
    }

    @Test func theLiftedPieceStaysSolidAtEveryFill() throws {
        // Row 24 / column 24 is inside the piece lifted from the corner.
        for fill in [0, 0.5, 1] { #expect(try alpha(fill: fill)[24][24] > 0.96) }
    }

    @Test func markStaysInsideItsBoxAndIsATemplate() throws {
        let full = try alpha(fill: 1)
        #expect(RoomPocketMark.image(fill: 0).isTemplate
            && full[0].allSatisfy { $0 < 0.05 }
            && full[31].allSatisfy { $0 < 0.05 })
    }

    @Test func tintedMarkIsAColouredNonTemplateImage() throws {
        // macOS ignores contentTintColor on a status item's template image, so the colour must be drawn into the image.
        let tint = NSColor(srgbRed: 0xC4 / 255, green: 0x24 / 255, blue: 0x2A / 255, alpha: 1)
        let image = RoomPocketMark.image(fill: 1, pointSize: 16, tint: tint)
        #expect(!image.isTemplate)
        let representation = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: representation))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: 32, height: 32), from: .zero, operation: .sourceOver, fraction: 1)
        let centre = try #require(representation.colorAt(x: 16, y: 16)?.usingColorSpace(.sRGB))
        #expect(abs(centre.redComponent - 0xC4 / 255) < 0.02
            && abs(centre.greenComponent - 0x24 / 255) < 0.02
            && abs(centre.blueComponent - 0x2A / 255) < 0.02
            && centre.alphaComponent > 0.99)
        #expect(RoomPocketMark.image(fill: 1).isTemplate)
    }

    @Test(.enabled("NSImage cannot load Resources/RoomMark.svg on this system") {
        await RoomPocketMarkTests.canLoadSVG()
    })
    func theFullMarkMatchesTheSVG() throws {
        // AppKit rasterises the SVG at a lower fidelity than Core Graphics at small sizes
        // (about 4.4% mean alpha difference at 32 px, 0.6% at 256 px, converging), so the
        // geometry is compared at 256 px where antialiasing no longer dominates.
        let pixels = 256
        let image = try #require(NSImage(contentsOf: Self.svgURL))
        let canvas = Double(pixels) * 64 / 48
        image.size = NSSize(width: canvas, height: canvas)
        // The template uses the board's 8 8 48 48 viewBox, cropping the
        // resource's 0 0 64 64 canvas without changing its geometry.
        let unit = canvas / 64
        let reference = try alpha(image: image, pixels: pixels,
            source: NSRect(x: 8 * unit, y: 8 * unit, width: 48 * unit, height: 48 * unit))
        let full = try alpha(image: RoomPocketMark.image(fill: 1, pointSize: 16), pixels: pixels)
        let differences = zip(reference.joined(), full.joined()).map { abs($0 - $1) }
        #expect(differences.reduce(0, +) / Double(differences.count) <= 0.01)
    }

    private static var svgURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/RoomMark.svg")
    }

    private static func canLoadSVG() -> Bool {
        NSImage(contentsOf: svgURL)?.isValid == true
    }

    private func alpha(fill: Double) throws -> [[Double]] {
        try alpha(image: RoomPocketMark.image(fill: fill, pointSize: 16))
    }

    private func alpha(image: NSImage, pixels: Int = 32, source: NSRect = .zero) throws -> [[Double]] {
        let representation = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let context = try #require(NSGraphicsContext(bitmapImageRep: representation))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels),
            from: source, operation: .sourceOver, fraction: 1)
        return (0..<pixels).map { y in
            (0..<pixels).map { x in
                Double(representation.colorAt(x: x, y: y)?.alphaComponent ?? 0)
            }
        }
    }

    private func count(_ grid: [[Double]], where predicate: (Double) -> Bool) -> Int {
        grid.joined().filter(predicate).count
    }

    /// Pixels of the 32 px image that lie wholly inside the pocket, in rows from the top.
    private func pocketPixels() -> [(x: Int, y: Int)] {
        let pocket = RoomPocketMark.pocketPath { x, y in CGPoint(x: (x - 8) * 2 / 3, y: (y - 8) * 2 / 3) }
        return (0..<32).flatMap { y in
            (0..<32).compactMap { x in
                let corners = [(x, y), (x + 1, y), (x, y + 1), (x + 1, y + 1)]
                return corners.allSatisfy { pocket.contains(CGPoint(x: $0.0, y: $0.1)) } ? (x: x, y: y) : nil
            }
        }
    }
}
