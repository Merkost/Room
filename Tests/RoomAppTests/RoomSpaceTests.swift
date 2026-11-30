import Foundation
import RoomCore
import Testing
@testable import RoomApp

/// What "Where is my space" says around its list.
@MainActor
struct RoomSpaceTests {
    private let gb: Int64 = 1_000_000_000

    private func report(importantFree: Int64 = 70_000_000_000) -> SpaceReport {
        SpaceReport.make(capacity: 500 * gb, free: 60 * gb, importantFree: importantFree,
                         volumes: VolumeSpace(system: 14 * gb, preboot: 11 * gb, recovery: 2 * gb, vm: 3 * gb, data: 400 * gb),
                         home: nil, places: [])
    }

    private func format(_ bytes: Int64) -> String { "\(bytes / gb) GB" }

    @Test func itSaysHowMuchMacOSCallsSystemDataAndWhatItCanClearItself() {
        let words = RoomSpaceWords.make(report: report(), snapshots: 3, hasHomeMap: true, format: format)
        #expect(words.headline == "440 GB used of 500 GB")
        #expect(words.systemData == "About 3 GB of what Room measured is what macOS usually calls System Data.")
        #expect(words.notes == [
            "macOS can clear about 10 GB more by itself when something needs the room.",
            "3 local Time Machine snapshots. macOS removes them itself as space runs short.",
        ])
    }

    @Test func withoutAMapItDoesNotGuessAtSystemData() {
        let words = RoomSpaceWords.make(report: report(importantFree: 0), snapshots: 0, hasHomeMap: false, format: format)
        #expect(words.systemData == nil, "most of what is unexplained would be the person's own files")
        #expect(words.notes.isEmpty)
    }

    @Test func oneSnapshotReadsAsOne() {
        let words = RoomSpaceWords.make(report: report(importantFree: 0), snapshots: 1, hasHomeMap: true, format: format)
        #expect(words.notes == ["1 local Time Machine snapshot. macOS removes it itself as space runs short."])
    }

    /// Reads that stay open until a test lets them finish.
    @MainActor private final class HeldReads {
        private(set) var count = 0
        private var waiting: [Int: CheckedContinuation<Void, Never>] = [:]

        func hold() async -> Int {
            count += 1
            let number = count
            await withCheckedContinuation { waiting[number] = $0 }
            return number
        }

        func release(_ number: Int) { waiting.removeValue(forKey: number)?.resume() }
    }

    private func heldModel(_ reads: HeldReads) -> RoomSpaceModel {
        RoomSpaceModel(read: { publish in
            let number = await reads.hold()
            await publish(RoomSpaceReading(snapshots: number))
        })
    }

    @Test func reopeningWhileTheOldReadStopsStillMeasures() async {
        let reads = HeldReads()
        let model = heldModel(reads)
        let first = Task { await model.refresh() }
        #expect(await RoomTestWait.until { reads.count == 1 })
        first.cancel()
        let second = Task { await model.refresh() }
        #expect(await RoomTestWait.until { reads.count == 2 })
        #expect(model.isReading)
        reads.release(2)
        await second.value
        #expect(model.reading.snapshots == 2)
        #expect(!model.isReading)
        reads.release(1)
        await first.value
        #expect(model.reading.snapshots == 2)
        #expect(!model.isReading)
    }

    @Test func aCancelledReadPublishesNothing() async {
        let reads = HeldReads()
        let model = heldModel(reads)
        let task = Task { await model.refresh() }
        #expect(await RoomTestWait.until { reads.count == 1 })
        task.cancel()
        reads.release(1)
        await task.value
        #expect(model.reading == RoomSpaceReading())
        #expect(!model.isReading)
    }

    @Test func eachPartPointsWhereItCanBeDealtWith() {
        #expect(RoomSpaceWords.action(for: "caches") == .caches)
        #expect(RoomSpaceWords.action(for: "developer") == .developer)
        #expect(RoomSpaceWords.action(for: "trash") == .trash)
        #expect(RoomSpaceWords.action(for: "downloads") == .diskMap)
        #expect(RoomSpaceWords.action(for: "system") == nil)
        #expect(RoomSpaceWords.action(for: "mail") == .mail && RoomSpaceWords.action(for: "messages") == .messages)
        #expect(RoomSpaceWords.action(for: "backups") == nil, "removed in Finder with the device, which Room can't open to")
        #expect(RoomSpaceWords.actionLabel(.mail, part: "mail", title: "Mail", hidden: false) == "Open Mail")
        #expect(RoomSpaceWords.action(for: SpaceReport.unexplainedID) == nil)
    }
}
