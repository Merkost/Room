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

    @Test func noAlertCarriesASizeWhileHideIsOn() throws {
        let outcomes = [
            RoomMoveOutcome(movedCount: 2, movedBytes: 5, failures: [:], withoutRecoveryInfo: 1),
            RoomMoveOutcome(movedCount: 2, movedBytes: 5, failures: [.inUse: 1], withoutRecoveryInfo: 0),
            RoomMoveOutcome(movedCount: 0, movedBytes: 0, failures: [.access: 2], withoutRecoveryInfo: 0)
        ]
        for outcome in outcomes {
            let alert = try #require(outcome.alert(format: { _ in "SIZE" }))
            #expect(!alert.title(hidden: true).contains("SIZE"))
            #expect(!alert.message.contains("SIZE"))
        }
    }
}
