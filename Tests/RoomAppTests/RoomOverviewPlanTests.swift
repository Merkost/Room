import CoreGraphics
import Foundation
import Testing
@testable import RoomApp

@Suite @MainActor
struct RoomOverviewPlanTests {
    private let normal = RoomOverviewPlanInput(capacityBytes: 994_000_000_000, freeBytes: 312_000_000_000, goalBytes: 50_000_000_000)

    @Test func planArrowsUseDescendingBytesAndStableIDs() {
        let details = RoomOverviewPlanPresentation(plan: normal, hidden: true, format: RoomFormat.gb)
        #expect(details.nextFocus(from: nil, step: 1) == .notMapped)
        #expect(details.nextFocus(from: .notMapped, step: 1) == .free)
        #expect(details.nextFocus(from: .free, step: -1) == .notMapped)
    }

    @Test func hiddenLabelsAndAccessibilityValuesContainNoSizesOrDotCounts() throws {
        let details = RoomOverviewPlanPresentation(plan: normal, hidden: true) { bytes in
            bytes == 312_000_000_000 ? "٣١٢ GB" : "٤ GB"
        }
        let free = try #require(details.rows.first { $0.id == .free })
        #expect(free.visualSize == "••• GB")
        #expect(details.rows.allSatisfy { $0.dots.isEmpty })
        let presentationText = [details.caption, details.accessibilityLabel, details.goalLabel ?? ""]
            + details.rows.flatMap { [$0.visualSize, $0.size, $0.spoken, $0.readout] }
        #expect(presentationText.allSatisfy { !$0.contains(where: \.isNumber) })
    }
}
