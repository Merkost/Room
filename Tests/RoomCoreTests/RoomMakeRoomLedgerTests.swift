import Foundation
import Testing
@testable import RoomCore

struct RoomMakeRoomLedgerTests {
    private let now = Date(timeIntervalSince1970: 50_000)
    private let device: UInt64 = 11
    private let free: Int64 = 1_000_000_000

    @Test func onlyObservedSameVolumeRiseAtTheThresholdIsAttributed() throws {
        let entry = try stageOne(bytes: 600_000_000)
        let advanced = try after(entry, freeGain: 300_000_000)
        #expect(advanced.stage == .emptied && advanced.observedGain == 300_000_000)
        let differentVolume = try after(entry, freeGain: 5_000_000_000, device: 12)
        #expect(differentVolume.observedGain == 0)
        #expect(differentVolume.stage == .emptiedNoGain)
    }

    @Test func anEarlierPartialRiseDoesNotTurnAnUnobservedEmptyingIntoAMeasuredGain() throws {
        var entry = try after(stageOne(bytes: 600_000_000), freeGain: 500_000_000)
        entry.attributionUncertain = true
        for stage in [RoomMakeRoomEntry.Stage.emptied, .partlyEmptied] {
            entry.stage = stage
            #expect(!RoomMakeRoomCopy.headline(entry, format: String.init).contains("Made"))
            #expect(RoomHistorySummary.make([entry]).madeBytes == 0)
        }
    }

    #if !ROOM_APP_STORE
    @Test func missingItemsOnAnUnavailableDiskRemainUnknown() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        var info = stat()
        try #require(lstat(root.path, &info) == 0)
        let realDevice = info.st_dev
        func observation(_ device: Int32) -> RoomTrashItemState {
            info.st_dev = device
            let identity = FileIdentity(info)
            let item = ActivityItem(id: UUID(), rootID: "sample", originalURL: root.appendingPathComponent(UUID().uuidString),
                trashURL: root.appendingPathComponent(UUID().uuidString), byteCount: 1, originalIdentity: identity,
                rootIdentity: identity, status: .trashed)
            return RoomTrashProbe.state(of: item, home: root)
        }
        #expect(observation(realDevice) == .gone)
        #expect(observation(realDevice &+ 99) == .unknown)
    }
    #endif

    @Test func noiseSmallMovesAndLongGapsNeverCreditGain() throws {
        let small = try stageOne(bytes: 200_000_000)
        let larger = try stageOne(bytes: 600_000_000)
        #expect(try after(small, freeGain: 500_000_000).observedGain == 0)
        #expect(try after(larger, freeGain: 200_000_000).observedGain == 0)
        let old = try after(larger, freeGain: 600_000_000, afterSeconds: 601)
        #expect(old.observedGain == 0 && old.attributionUncertain)
    }

    @Test func absentSamplesAndUnknownObservationsPreserveEvidence() throws {
        let entry = try stageOne(bytes: 600_000_000)
        let later = now.addingTimeInterval(60)
        let reading = RoomCapacitySample(freeBytes: free, device: device, at: later)
        let gone = RoomTrashObservation(presentBytes: 0, goneBytes: entry.movedBytes, restoredBytes: 0, canObserve: true)
        #expect(RoomMakeRoomLedger.advance([entry], observations: [:], sample: reading, now: later) == [entry])
        #expect(RoomMakeRoomLedger.advance([entry], observations: [entry.id: gone], sample: nil, now: later) == [entry])
    }

    @Test func changedModeDoesNotEstablishThatAnItemLeftTrash() {
        let identity: (device: UInt64, inode: UInt64, mode: UInt16) = (11, 50, 0o100600)
        let altered = RoomStatProbe.object(device: 11, inode: 50, mode: 0o100640)
        #expect(RoomTrashPresence.direct(hasTrashURL: true, trash: altered, original: .missing,
            trashIdentity: identity, originalIdentity: identity) == .unknown)
        #expect(RoomTrashPresence.direct(hasTrashURL: true, trash: .missing, original: altered,
            trashIdentity: identity, originalIdentity: identity) == .unknown)
    }

    @Test func anEntryNeverObservableForThirtyDaysStopsBeingChecked() throws {
        let entry = try stageOne(bytes: 600_000_000)
        let late = now.addingTimeInterval(RoomMakeRoomLedger.closeAfter + 60)
        let reading = RoomCapacitySample(freeBytes: free, device: device, at: late)
        #expect(RoomMakeRoomLedger.needsChecks([entry]))
        let next = RoomMakeRoomLedger.advance([entry], observations: [:], sample: reading, now: late)
        #expect(next.first?.closed == true)
        #expect(!RoomMakeRoomLedger.needsChecks(next))
        let soon = now.addingTimeInterval(3600)
        let early = RoomMakeRoomLedger.advance([entry], observations: [:],
            sample: RoomCapacitySample(freeBytes: free, device: device, at: soon), now: soon)
        #expect(early.first?.closed == false)
    }

    @Test func theThirtyDayCloseCountsFromTheLastSuccessfulObservation() throws {
        var recent = try stageOne(bytes: 600_000_000)
        recent.lastChangedAt = now.addingTimeInterval(-40 * 86_400)
        recent.lastChecked = now.addingTimeInterval(-3600)
        var stale = recent
        stale.lastChecked = now.addingTimeInterval(-31 * 86_400)
        let reading = RoomCapacitySample(freeBytes: free, device: device, at: now)
        let unknown = RoomMakeRoomLedger.advance([recent, stale], observations: [:], sample: reading, now: now)
        #expect(unknown[0].closed == false, "unchanged for 40 days but observed an hour ago stays open")
        #expect(unknown[1].closed == true, "no successful observation for 31 days closes")
    }

    @Test func backwardsClockLeavesEvidenceUnchanged() throws {
        let entry = try stageOne(bytes: 600_000_000)
        let rolledBack = try after(entry, freeGain: 600_000_000, afterSeconds: -1)
        #expect(rolledBack == entry)
    }

    @Test func adoptedReceiptsNeverBecomeMade() throws {
        let entry = try #require(RoomMakeRoomEntry.adopted(receiptID: UUID(), movedAt: now, movedBytes: 600_000_000, itemCount: 1))
        let result = try after(entry, freeGain: 600_000_000)
        #expect(result.stage == .emptiedNoGain && result.observedGain == 0)
        #expect(RoomMakeRoomCopy.headline(result, format: String.init) == "Gone from Trash")
        #expect(RoomHistorySummary.make([result]).madeCount == 0)
    }

    @Test func observationFailsClosedIfOneItemIsUnknown() {
        let observation = RoomTrashPresence.observation([(30, .present), (70, .unknown)])
        #expect(observation == nil)
        let unobservable = RoomTrashPresence.observation([(30, .present), (70, .unobservable)])
        #expect(unobservable?.canObserve == false)
    }

    private func stageOne(bytes: Int64) throws -> RoomMakeRoomEntry {
        try #require(RoomMakeRoomEntry.stageOne(receiptID: UUID(), movedAt: now, movedBytes: bytes, itemCount: 1,
            itemsDevice: device, sample: RoomCapacitySample(freeBytes: free, device: device, at: now)))
    }

    private func after(_ entry: RoomMakeRoomEntry, freeGain: Int64, device: UInt64 = 11,
                       afterSeconds: TimeInterval = 60) throws -> RoomMakeRoomEntry {
        let later = now.addingTimeInterval(afterSeconds)
        let sample = RoomCapacitySample(freeBytes: free + freeGain, device: device, at: later)
        let gone = RoomTrashObservation(presentBytes: 0, goneBytes: entry.movedBytes, restoredBytes: 0, canObserve: true)
        return try #require(RoomMakeRoomLedger.advance([entry], observations: [entry.id: gone], sample: sample, now: later).first)
    }
}
