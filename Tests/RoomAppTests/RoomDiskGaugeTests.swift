import AppKit
import Foundation
import Testing
@testable import RoomApp

/// The status item's disk reading is a ring that fills with how full the disk is.
@MainActor
struct RoomDiskGaugeTests {
    private let gb: Int64 = 1_000_000_000

    private func output(free: Int64?, capacity: Int64?, value: RoomMenuBarValueMode = .disk,
                        layout: RoomMenuBarLayoutMode = .inline) -> RoomMenuBarOutput {
        RoomMenuBarPresentation.make(RoomMenuBarInput(value: value, layout: layout, icon: .symbol,
            memoryUsedBytes: 8 * gb, memoryTotalBytes: 16 * gb, pressure: .normal,
            diskFreeBytes: free, diskCapacityBytes: capacity), format: .fixtureGigabytes)
    }

    @Test func theRingShowsHowFullTheDiskIs() {
        #expect(output(free: 125 * gb, capacity: 500 * gb).diskUsed == 0.75)
        #expect(output(free: 500 * gb, capacity: 500 * gb).diskUsed == 0)
        #expect(output(free: 0, capacity: 500 * gb).diskUsed == 1)
        #expect(output(free: nil, capacity: 500 * gb).diskUsed == nil, "no reading, no ring")
        #expect(output(free: 125 * gb, capacity: nil).diskUsed == nil)
        #expect(output(free: 125 * gb, capacity: 500 * gb, value: .memory).diskUsed == nil)
        #expect(output(free: 125 * gb, capacity: 500 * gb, value: .both, layout: .stacked).diskUsed == 0.75)
    }

    @Test func smallChangesDoNotRedrawIt() {
        let a = output(free: 125 * gb, capacity: 500 * gb), b = output(free: 126 * gb, capacity: 500 * gb)
        #expect(a.diskUsed == b.diskUsed)
    }

    @Test func settingsPassTheDiskSize() {
        let defaults = UserDefaults(suiteName: roomTestSuite("RoomDiskGauge-\(UUID())"))!
        let input = RoomMenuBarSettings.makeInput(defaults: defaults, memoryReport: nil,
                                                  diskCapacityBytes: 500 * gb, diskAvailableBytes: 125 * gb)
        #expect(input.diskCapacityBytes == 500 * gb)
    }

    @Test func aGoalThatIsSwitchedOffNeverWarns() {
        let defaults = UserDefaults(suiteName: roomTestSuite("RoomDiskGoalOff-\(UUID())"))!
        defaults.set("disk", forKey: RoomMenuBarSettings.valueKey)
        defaults.set(50 * gb, forKey: RoomMenuBarSettings.goalBytesKey)
        func shown() -> RoomMenuBarOutput {
            RoomMenuBarPresentation.make(RoomMenuBarSettings.makeInput(defaults: defaults, memoryReport: nil,
                diskCapacityBytes: 500 * gb, diskAvailableBytes: 47 * gb), format: .fixtureGigabytes)
        }
        #expect(shown().diskBelowGoal && shown().tint == .elevated, "on until it is switched off")
        defaults.set(false, forKey: RoomMenuBarSettings.goalEnabledKey)
        #expect(!shown().diskBelowGoal && shown().tint == .none)
        #expect(!shown().accessibilityValue.contains("goal"))
    }

    /// Alpha at a clock position on the ring, or at the centre when `hour` is nil, drawn at 4x.
    private func alpha(_ image: NSImage, hour: Double?) throws -> CGFloat {
        let side = 64
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        let angle = (hour ?? 0) / 12 * 2 * .pi
        let radius = hour == nil ? 0 : Double(side) / 2 * RoomDiskGauge.radiusShare
        // Bitmap rows run downwards, so twelve o'clock is a smaller y.
        let x = Int(Double(side) / 2 + sin(angle) * radius), y = Int(Double(side) / 2 - cos(angle) * radius)
        return try #require(rep.colorAt(x: x, y: y)).alphaComponent
    }

    @Test func itFillsClockwiseFromTheTopOverAFaintTrack() throws {
        let image = RoomDiskGauge.image(used: 0.5, pointSize: 16)
        #expect(image.isTemplate, "it follows the menu bar's own ink")
        #expect(try alpha(image, hour: 3) > 0.9, "used")
        let free = try alpha(image, hour: 9)
        #expect(free > 0.1 && free < 0.5, "the free part stays as a faint track")
        #expect(try alpha(image, hour: nil) < 0.05, "empty in the middle")
    }

    @Test func belowTheGoalItAddsADotAndKeepsTheMenuBarsInk() throws {
        let image = RoomDiskGauge.image(used: 0.9, pointSize: 16, belowGoal: true)
        #expect(image.isTemplate, "no colour of its own, which can vanish into a wallpaper")
        #expect(try alpha(image, hour: nil) > 0.9)
    }
}
