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

    @Test func mappedRowsIdentifySafeHomeRelativeLocationsAndNamedContributors() {
        #expect(RoomSpaceWords.location(for: "downloads") == "Downloads")
        #expect(RoomSpaceWords.location(for: "documents") == "Documents")
        #expect(RoomSpaceWords.location(for: "folder:Studio") == "Studio")
        #expect(RoomSpaceWords.location(for: "folder:../secret") == nil)
        #expect(RoomSpaceWords.location(for: "folder:/etc") == nil)
        #expect(RoomSpaceWords.location(for: "appData") == "Library/Application Support")
        let words = RoomSpaceWords.make(report: report(), snapshots: nil, hasHomeMap: true, format: format)
        #expect(words.contributors.map(\.title) == ["Swap and sleep files"])
        #expect(words.contributors.map(\.bytes) == [3 * gb])
    }

    @Test func itSaysHowMuchMacOSCallsSystemDataAndWhatItCanClearItself() {
        let words = RoomSpaceWords.make(report: report(), snapshots: 3, hasHomeMap: true, format: format)
        #expect(words.headline == RoomHeadline(figure: "440 GB", words: "used"))
        #expect(words.systemData == "About 3 GB of this is what macOS usually calls System Data.")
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

    @Test func onlyLocalTimeMachineSnapshotsAreCounted() {
        let listing = """
        Snapshots for disk /:
        com.apple.os.update-111
        com.apple.TimeMachine.2026-12-07-093001.local
        com.apple.os.update-MSUPrepareUpdate
        com.apple.TimeMachine.2026-12-07-103002.local
        """
        #if ROOM_APP_STORE
        #expect(RoomSpaceReader.snapshots(read: {
            Issue.record("The Store should leave snapshot counts unknown without reading the system list")
            return Data(listing.utf8)
        }) == nil)
        #else
        #expect(RoomSpaceReader.snapshots(read: { Data(listing.utf8) }) == 2)
        #expect(RoomSpaceReader.snapshots(read: { Data("com.apple.os.update-111".utf8) }) == 0)
        #expect(RoomSpaceReader.snapshots(read: { nil }) == nil)
        #endif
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
        #expect(RoomSpaceWords.action(for: "intelligence") == .intelligence, "only macOS manages its models")
        #expect(RoomSpaceWords.Action.intelligence.settings != nil && RoomSpaceWords.Action.mail.settings == nil)
        #expect(RoomSpaceWords.action(for: "simulators") == .developer)
        #expect(RoomSpaceWords.action(for: "assets") == nil)
    }

    @Test func everyPartHasOneGroupAndTheSmallOnesShareARoom() {
        let places = ["applications", "appData", "sandboxed", "assets", "otherLibrary", "librarySupport"].enumerated().map { index, id in
            SpacePlace(id: id, title: id, note: "", bytes: Int64(20 - index) * gb)
        }
        let report = SpaceReport.make(capacity: 500 * gb, free: 60 * gb, importantFree: 60 * gb,
            volumes: VolumeSpace(system: 2 * gb, preboot: 0, recovery: 0, vm: 1 * gb, data: 400 * gb), home: nil,
            places: places + [SpacePlace(id: "temporary", title: "Temporary files", note: "", bytes: 1 * gb),
                              SpacePlace(id: "shared", title: "Shared folder", note: "", bytes: 2 * gb)])
        let columns = RoomSpaceGroup.columns(report.parts, format: format)
        #expect(columns.map(\.group) == [.tools, .yours, .apps, .unseen])
        #expect(columns.reduce(0) { $0 + $1.bytes } == report.parts.reduce(0) { $0 + $1.bytes }, "nothing is lost")
        let last = columns[2].parts.last
        #expect(last?.title == "3 smaller" && last?.note == "librarySupport 15 GB, macOS 2 GB, and Swap and sleep files 1 GB.")
    }

    @Test func lengthsFollowTheSizesAboveAMinimum() {
        let lengths = RoomSpaceGroup.lengths([300 * gb, 100 * gb, gb], in: 620, gap: 10, minimum: 100, hidden: false)
        #expect(lengths.map { $0.rounded() } == [375, 125, 100])
        #expect(Set(RoomSpaceGroup.lengths([300 * gb, gb], in: 610, gap: 10, minimum: 100, hidden: true)) == [300],
                "with Hide on a width would say how big it is")
        #expect(RoomSpaceGroup.lengths([], in: 100, gap: 10, minimum: 10, hidden: false).isEmpty)
        #expect(RoomSpaceGroup.lengths([gb, gb], in: 0, gap: 10, minimum: 10, hidden: false) == [0, 0])
    }
}
