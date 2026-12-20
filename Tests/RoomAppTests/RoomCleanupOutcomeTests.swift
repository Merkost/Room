import Testing
@testable import RoomApp
import RoomCore

struct RoomCleanupOutcomeTests {
    private let gb: (Int64) -> String = { "\($0 / 1_000_000_000) GB" }

    @Test func aTitleThatCarriesASizeHasAQuietFormWhileHideIsOn() throws {
        let outcome = RoomMoveOutcome(movedCount: 2, movedBytes: 3_000_000_000, failures: [:], withoutRecoveryInfo: 1)
        let alert = try #require(outcome.alert(format: gb))
        #expect(alert.title(hidden: false) == "Moved 3 GB to Trash")
        #expect(alert.title(hidden: true) == "Moved to Trash")
        #expect(!alert.title(hidden: true).contains("GB"))
    }

    @Test func aTitleWithoutASizeIsTheSameWhenHidden() throws {
        let outcome = RoomMoveOutcome(movedCount: 0, movedBytes: 0, failures: [.inUse: 2], withoutRecoveryInfo: 0)
        let alert = try #require(outcome.alert(format: gb))
        #expect(alert.title(hidden: true) == alert.title(hidden: false))
    }
}
