import Foundation
@testable import RoomCore
import Testing
@testable import RoomApp

@MainActor
struct RoomRegrowthTests {
    private let mb: Int64 = 1_000_000
    private let gb: Int64 = 1_000_000_000
    private let start = Date(timeIntervalSinceReferenceDate: 700_000_000)

    private func identity(_ inode: UInt64) -> FileIdentity {
        FileIdentity(device: 1, inode: inode, modifiedSeconds: 0, modifiedNanoseconds: 0, changedSeconds: 0,
                     changedNanoseconds: 0, byteCount: 0, mode: 0)
    }

    /// A different file at the same path: regrown.
    private func seen(_ bytes: Int64, inode: UInt64 = 2) -> RoomRegrowth.Seen { .init(bytes: bytes, identity: identity(inode)) }

    private func receipt(_ path: String, bytes: Int64, at date: Date, restored: Bool = false) -> RoomActivity {
        let item = RoomActivityItem(id: UUID(), name: "Cache", path: path, message: "", isRestored: restored,
                                    canRestore: true, bytes: bytes, identity: identity(1))
        return RoomActivity(id: UUID(), date: date, bytes: bytes, itemCount: 1, restoredCount: restored ? 1 : 0,
                            errorCount: 0, canRestore: true, title: "Caches", details: [item])
    }

    @Test func aLaterScanThatFindsAFairShareAgainIsEvidence() {
        let moved = receipt("/Users/example/Library/Caches/Yarn", bytes: 3 * gb, at: start)
        let scanned = start.addingTimeInterval(36 * 3_600)
        let found = RoomRegrowth.observe([moved], found: ["/Users/example/Library/Caches/Yarn": seen(gb)], scannedAt: scanned)
        #expect(found.count == 1)
        #expect(found.first?.days == 2)
        #expect(found.first?.label == "Back within 2 days")
        #expect(found.first?.isFast == true)
    }

    @Test func littleBackRestoredItemsAndEarlierScansAreNotEvidence() {
        let path = "/Users/example/Library/Caches/Yarn"
        let later = start.addingTimeInterval(86_400)
        #expect(RoomRegrowth.observe([receipt(path, bytes: 3 * gb, at: start)], found: [path: seen(200 * mb)], scannedAt: later).isEmpty)
        #expect(RoomRegrowth.observe([receipt(path, bytes: 3 * gb, at: start, restored: true)], found: [path: seen(3 * gb)],
                                     scannedAt: later).isEmpty)
        #expect(RoomRegrowth.observe([receipt(path, bytes: 3 * gb, at: later)], found: [path: seen(3 * gb)], scannedAt: start).isEmpty)
        #expect(RoomRegrowth.observe([receipt(path, bytes: 3 * gb, at: start)], found: [:], scannedAt: later).isEmpty)
        // Finder's Put Back returns the same file: not growth. Unknown identity says nothing either.
        #expect(RoomRegrowth.observe([receipt(path, bytes: 3 * gb, at: start)], found: [path: seen(3 * gb, inode: 1)],
                                     scannedAt: later).isEmpty)
        #expect(RoomRegrowth.observe([receipt(path, bytes: 3 * gb, at: start)],
                                     found: [path: .init(bytes: 3 * gb, identity: nil)], scannedAt: later).isEmpty)
        // Receipts from before "Forget history…" stay out.
        #expect(RoomRegrowth.observe([receipt(path, bytes: 3 * gb, at: start)], found: [path: seen(3 * gb)],
                                     scannedAt: later, since: start.addingTimeInterval(60)).isEmpty)
    }

    @Test func scansWithoutApplicableReceiptsSkipThePathTable() {
        let path = "/Users/example/Library/Caches/A"
        var reads = 0
        func table() -> [String: RoomRegrowth.Seen] {
            reads += 1
            return [path: seen(gb)]
        }
        let later = start.addingTimeInterval(3600)
        let moved = receipt(path, bytes: gb, at: start)
        let restored = receipt(path, bytes: gb, at: start, restored: true)
        let empty = RoomRegrowth.observe([], found: table(), scannedAt: later)
        let restoredOnly = RoomRegrowth.observe([restored], found: table(), scannedAt: later)
        let forgotten = RoomRegrowth.observe([moved], found: table(), scannedAt: later, since: later)
        #expect(empty.isEmpty && restoredOnly.isEmpty && forgotten.isEmpty)
        #expect(reads == 0)
        let match = RoomRegrowth.observe([moved], found: table(), scannedAt: later)
        #expect(match.first?.path == path && reads == 1)
    }

    @Test func historyChecksSkipUnneededPathsAndPickTheSameWinnerInEitherOrder() throws {
        let suite = "RoomHistoryPaths-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let day = start.addingTimeInterval(86_400)
        let store = RoomRegrowthStore(defaults: defaults, now: { day })
        let a = "/Users/example/Caches/A", b = "/Users/example/Caches/B"
        var checks = 0
        func paths() -> Set<String> {
            checks += 1
            return [a, b, b + "/more"]
        }
        let empty = store.fastest(in: paths())
        #expect(empty == nil && checks == 0)
        let entries = [b, a].map { RoomRegrowth(path: $0, movedAt: start, movedBytes: gb, seenAt: day, seenBytes: gb) }
        store.record(entries, now: day)
        let winner = store.fastest(in: paths())
        #expect(winner?.path == a && checks == 1)
        #expect(store.fastest(in: [b])?.path == b)
        #expect(store.fastest([b, a]) == winner)
        store.forget()
        let cleared = store.fastest(in: paths())
        #expect(cleared == nil && checks == 1)
    }

    @Test func missingPathsAndSystemAliasesMatchButCaseAndUserLinksStayDistinct() throws {
        let suite = "RoomHistoryKeys-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let day = start.addingTimeInterval(86_400)
        let store = RoomRegrowthStore(defaults: defaults, now: { day })
        let path = "/tmp/\(suite)/File"
        let old = RoomRegrowth(path: path, movedAt: start, movedBytes: gb, seenAt: day, seenBytes: gb)
        store.record([old], now: day)
        let alias = "/private" + path
        #expect(store.fastest([alias]) == old)
        #expect(store.fastest([alias.lowercased()]) == nil)
        #expect(store.fastest([alias + ".bak"]) == nil)
        #expect(store.fastest([path + "/../File"]) == old)
        #expect(store.fastest(["/Users/test/tmp/\(suite)/File"]) == nil)
        #expect(RoomRegrowthStore(defaults: defaults, now: { day }).fastest([alias]) == old)
        let moved = receipt(path, bytes: gb, at: start)
        let observed = RoomRegrowth.observe([moved], found: [RoomRegrowth.scanKey(alias): seen(gb)], scannedAt: day)
        #expect(observed.count == 1 && observed.first?.path == alias)
    }

    @Test func eachReceiptShowsItsOwnReturnAndOldEvidenceStopsSteering() throws {
        let suite = "RoomRegrowthReceipts-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var clock = start.addingTimeInterval(10 * 86_400)
        let store = RoomRegrowthStore(defaults: defaults, now: { clock })
        let a = "/Users/example/Library/Caches/A", b = "/Users/example/Library/Caches/B"
        let first = RoomActivity(id: UUID(), date: start, bytes: 2 * gb, itemCount: 2, restoredCount: 0, errorCount: 0,
                                 canRestore: true, title: "Caches", details: [
                                     RoomActivityItem(id: UUID(), name: "A", path: a, message: "", isRestored: false, canRestore: true, bytes: gb),
                                     RoomActivityItem(id: UUID(), name: "B", path: b, message: "", isRestored: false, canRestore: true, bytes: gb)])
        let later = start.addingTimeInterval(5 * 86_400)
        store.record([RoomRegrowth(path: b, movedAt: start, movedBytes: gb, seenAt: start.addingTimeInterval(3 * 86_400), seenBytes: gb),
                      RoomRegrowth(path: a, movedAt: later, movedBytes: gb, seenAt: later.addingTimeInterval(86_400), seenBytes: gb)],
                     now: clock)
        #expect(store.returned(after: first)?.path == b)
        clock = start.addingTimeInterval(200 * 86_400)
        #expect(store.fastest([a, b]) == nil)
        store.forget()
        #expect(store.forgottenAt == clock)
    }

    @Test func theStoreKeepsTheLatestMoveAndForgetsOldEvidence() throws {
        let defaults = try #require(UserDefaults(suiteName: "RoomRegrowthTests-\(UUID().uuidString)"))
        let clock = { self.start.addingTimeInterval(2 * 86_400) }
        let store = RoomRegrowthStore(defaults: defaults, now: clock)
        let path = "/Users/example/Library/Caches/npm"
        let first = RoomRegrowth(path: path, movedAt: start, movedBytes: gb, seenAt: start.addingTimeInterval(86_400), seenBytes: gb)
        store.record([first], now: first.seenAt)
        #expect(store.fastest([path])?.days == 1)
        #expect(RoomRegrowthStore(defaults: defaults, now: clock).fastest([path]) == first)
        let slow = RoomRegrowth(path: path, movedAt: start.addingTimeInterval(10 * 86_400), movedBytes: gb,
                                seenAt: start.addingTimeInterval(30 * 86_400), seenBytes: gb)
        store.record([slow], now: slow.seenAt)
        #expect(store.byPath[path] == slow)
        #expect(store.fastest([path]) == nil)
        store.record([], now: start.addingTimeInterval(200 * 86_400))
        #expect(store.byPath.isEmpty)
    }

    @Test func makeRoomTriesWhatComesBackFastLast() {
        func cache(_ id: String, _ bytes: Int64, back: Int? = nil) -> RoomMakeRoomPlan.Candidate {
            .init(id: id, bytes: bytes, kind: .cache(.init(loss: .rebuilds, proof: .rule)), paths: ["/tmp/\(id)"],
                  scannedDevice: 14, returnsWithin: back)
        }
        let quick = cache("yarn", 9 * gb, back: 2)
        #expect(quick.tier == .growsBack)
        #expect(cache("slow", gb, back: 30).tier == .rebuilds)
        let small = RoomMakeRoomPlan.plan(from: [quick, cache("xcode", 5 * gb)], target: 4 * gb)
        #expect(small.pickedIDs == ["xcode"])
        let large = RoomMakeRoomPlan.plan(from: [quick, cache("xcode", 5 * gb)], target: 12 * gb)
        #expect(large.pickedIDs == ["xcode", "yarn"])
        #expect(large.groups.last?.tier == .growsBack)
    }
}
