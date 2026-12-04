import Foundation
import Testing
@testable import RoomApp

/// REVIEW 2026-11-23 §3 Caches (ready state): lead with what clicking does, show the last result as a number.
@MainActor
struct RoomCachesReadyTests {
    @Test func leadSaysAScanOnlyReads() {
        let lead = RoomCachesReadyCopy.lead(needsFolder: false)
        #expect(lead.contains("only reads"))
        #expect(lead.contains("review before anything moves to Trash"))
        #expect(RoomCachesReadyCopy.lead(needsFolder: true) == "Choose a folder to scan, then review what can move to Trash.",
                "the Store folder sentence is unchanged")
    }
}

struct RoomCachesProgressTests {
    @Test func determinateWhenCountKnown() {
        #expect(RoomCachesProgress.isDeterminate(total: 11))
        #expect(RoomCachesProgress.line(completed: 4, total: 11) == "Scanning, 4 of 11 places")
        #expect(RoomCachesProgress.line(completed: 12, total: 11) == "Scanning, 11 of 11 places", "never past the total")
    }

    @Test func indeterminateUntilTheEngineReports() {
        #expect(!RoomCachesProgress.isDeterminate(total: 0))
        #expect(RoomCachesProgress.line(completed: 0, total: 0) == nil)
    }
}
