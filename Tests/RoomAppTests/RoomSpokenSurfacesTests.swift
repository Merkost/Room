import Foundation
import Testing
@testable import RoomApp

/// What is drawn and what VoiceOver hears for the activity pill and the dock, with Hide on and off.
@MainActor
struct RoomSpokenSurfacesTests {
    private func hasDigit(_ text: String) -> Bool { text.contains(where: \.isNumber) }

    @Test func theActivityPillSaysNoFigureOrPlaceWhileHideIsOn() {
        let receipt = RoomActivityPillState.Receipt(id: UUID(), sentence: "Moved 8.4 GB to Trash", canRestore: true)
        let states: [RoomActivityPillState] = [
            .idle(freeBytes: 312_000_000_000),
            .scanning(tool: .diskMap, location: "Clients", files: 10, bytes: 5_000_000),
            .moved(receipt), .made(receipt),
            .needsAccess(folders: 2), .stopped(measured: 7, of: 12), .ok(sentence: "Mapped 1,428,600 files"),
            .failed(action: "Couldn’t move 2 items to Trash")
        ]
        for state in states {
            #expect(!hasDigit(state.label(hidden: true)), "\(state) label")
            #expect(!hasDigit(state.spoken(hidden: true)), "\(state) spoken")
            #expect(!state.label(hidden: true).contains("Clients") && !state.spoken(hidden: true).contains("Clients"))
        }
        #expect(RoomActivityPillState.moved(receipt).label(hidden: false) == "Moved 8.4 GB to Trash")
        #expect(RoomActivityPillState.moved(receipt).label(hidden: true) == "Moved •.• GB to Trash")
        #expect(RoomActivityPillState.moved(receipt).spoken(hidden: true) == "Moved to Trash. Size hidden.")
        #expect(RoomActivityPillState.scanning(tool: .diskMap, location: "Clients", files: 1, bytes: 1).label(hidden: false) == "Clients")
        #expect(RoomActivityPillState.scanning(tool: .diskMap, location: "Clients", files: 1, bytes: 1).label(hidden: true)
                == "Scanning · details hidden")
        #expect(RoomActivityPillState.idle(freeBytes: 312_000_000_000).spoken(hidden: true) == "Free space hidden")
    }

    @Test func theDockSpeaksASizeOnlyWhenHideIsOff() {
        #expect(RoomDock.spokenValue(.size("64 GB"), hidden: false) == "64 GB")
        #expect(RoomDock.spokenValue(.size("64 GB"), hidden: true) == "size hidden")
        #expect(RoomDock.spokenValue(.words("Clear"), hidden: true) == "Clear")
        #expect(RoomDock.spokenValue(.none, hidden: true) == "")
    }
}
