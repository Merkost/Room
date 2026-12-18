import Darwin
import Foundation
import Synchronization
import Testing
@testable import RoomCore

@Suite("Disk growth by installed app")
struct AppGrowthTests {
    private let mb: Int64 = 1_000_000

    private func measured(_ path: String, _ megabytes: Int64, app: String? = "a", name: String = "Canvas",
                          complete: Bool = true) -> SizedPlace {
        SizedPlace(id: path, name: name, bytes: megabytes * mb, complete: complete, ownerKey: app)
    }

    @Test func combinesSmallChangesBeforeApplyingTheThresholdAndRanking() {
        let before = [measured("cache", 100), measured("support", 10), measured("update", 70)]
        let after = [measured("cache", 700), measured("support", 610), measured("update", 40),
                     measured("other", 1_100, app: "b", name: "Other")]
        #expect(GrowthWatch.causes(from: before, to: after) == [
            GrowthCause(name: "Canvas", grew: 1_170 * mb), GrowthCause(name: "Other", grew: 1_100 * mb),
        ])
        #expect(GrowthWatch.causes(from: before, to: Array(after.reversed()))
            == GrowthWatch.causes(from: before, to: after))
    }

    @Test func movesAndShrinkingDataOffsetGrowingCaches() {
        let before = [measured("cache", 20), measured("support", 4_000)]
        #expect(GrowthWatch.causes(from: before, to: [measured("cache", 3_000), measured("support", 1_500)]).isEmpty)
        #expect(GrowthWatch.causes(from: before, to: [measured("cache", 4_020)]).isEmpty)
        #expect(GrowthWatch.causes(from: before, to: [measured("new", 5_020, name: "New Canvas")])
            == [GrowthCause(name: "New Canvas", grew: 1_000 * mb)])
    }

    @Test func twoIdenticalNamesNeverCombineAndAChangedOwnerNeedsAFreshBaseline() {
        let before = [measured("a", 200), measured("b", 200, app: "b"), measured("c", 50, app: nil)]
        let after = [measured("a", 800), measured("b", 800, app: "b"), measured("c", 900, app: nil)]
        #expect(GrowthWatch.causes(from: before, to: after).isEmpty)
        let changed = [measured("a", 2_500, app: "b"), measured("b", 800, app: "b"), measured("c", 2_000, app: "a")]
        #expect(GrowthWatch.causes(from: before, to: changed).isEmpty)
        #expect(GrowthWatch.causes(from: [measured("a", 1_200)], to: [measured("a", 4_000, app: nil)]).isEmpty)
    }

    @Test func onlyACompletePreviousGroupCanExplainGrowth() {
        let old = [measured("cache", 10), measured("support", 200, complete: false)]
        let current = [measured("cache", 3_000), measured("support", 500)]
        #expect(GrowthWatch.causes(from: old, to: current).isEmpty)
        let partial = [measured("cache", 4_500, complete: false)]
        #expect(GrowthWatch.causes(from: current, to: partial) == [GrowthCause(name: "Canvas", grew: 1_000 * mb)])
        let huge = SizedPlace(id: "bad", name: "Canvas", bytes: .max, complete: true, ownerKey: "a")
        #expect(GrowthWatch.causes(from: old, to: current + [huge]).isEmpty)
        #expect(GrowthWatch.causes(from: current, to: partial + [huge]).isEmpty)
    }

    @Test func measurementUsesPrivateKeysAndCountsSharedFilesOnce() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let support = home.appendingPathComponent("Library/Application Support/Canvas")
        let cache = home.appendingPathComponent("Library/Caches/io.example.Draw")
        let update = home.appendingPathComponent("Library/Caches/io.example.Draw.ShipIt")
        let unknown = home.appendingPathComponent("Library/Caches/io.example.Draw.archive")
        for folder in [support, cache, update, unknown] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let file = support.appendingPathComponent("test")
        try Data(repeating: 2, count: 2_000_000).write(to: file)
        try files.linkItem(at: file, to: cache.appendingPathComponent("second"))
        let index = InstalledFolderOwners(["io.example.Draw": "Canvas"])
        let places = GrowthWatch.measure(home: home, index: index, deadline: .distantFuture)
        let known = places.filter { $0.ownerKey != nil }
        #expect(places.count == 4 && known.count == 3)
        #expect(Set(places.map(\.id)).count == 4 && Set(known.map(\.ownerKey)).count == 1)
        #expect(places.allSatisfy { $0.complete })
        #expect(known.allSatisfy { $0.name == "Canvas" })
        #expect(known.reduce(Int64(0)) { $0 + $1.bytes } >= 2_000_000)
        #expect(known.reduce(Int64(0)) { $0 + $1.bytes } < 3_000_000)
        let stored = String(decoding: try JSONEncoder().encode(places.map(\.baseline)), as: UTF8.self)
        #expect(!stored.contains(home.lastPathComponent) && !stored.contains("io.example") && !stored.contains("Canvas"))
        let prior = try JSONDecoder().decode([SizedPlace].self, from: Data(stored.utf8))
        #expect(GrowthWatch.causes(from: prior, to: places).isEmpty)
        #expect(GrowthWatch.measure(home: home, index: index, deadline: .distantFuture, isCancelled: { true }).isEmpty)
        let late = GrowthWatch.measure(home: home, index: index, deadline: .distantPast)
        #expect(late.count == places.count && late.allSatisfy { !$0.complete && $0.bytes == 0 })
    }

    @Test func duplicateToolNamesNeverIncludeTheAccountName() throws {
        let home = URL(fileURLWithPath: "/private/tmp/Room-private-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        for folder in [".gradle", "Library/Caches/Gradle"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let labels = GrowthWatch.places(home: home, owners: [:]).map(\.name)
        #expect(Set(labels) == ["Gradle (Home)", "Gradle (Caches)"])
    }

    @Test func legacyStateDecodesWithoutTurningExistingDataIntoGrowth() throws {
        let old = #"[{"id":"/home/c","name":"Canvas","bytes":2500000000,"complete":true}]"#
        let prior = try JSONDecoder().decode([SizedPlace].self, from: Data(old.utf8))
        #expect(prior.first?.ownerKey == nil)
        #expect(GrowthWatch.causes(from: prior, to: [measured("/home/c", 2_800)]).isEmpty)
        #expect(GrowthWatch.causes(from: prior, to: [measured("/home/c", 3_600, app: nil)]) ==
            [GrowthCause(name: "Canvas", grew: 1_100 * mb)])
    }

    @Test func macOSSwapMustGrowBetweenTwoActualMeasurements() {
        let old = SizedPlace(id: "system.swap", name: "macOS swap", bytes: 2_000 * mb, complete: true)
        let new = SizedPlace(id: "system.swap", name: "macOS swap", bytes: 8_000 * mb, complete: true)
        let cache = measured("cache", 1_000)
        #expect(GrowthWatch.causes(from: [cache], to: [cache, new]).isEmpty)
        #expect(GrowthWatch.causes(from: [old], to: [old, cache]).isEmpty)
        #expect(GrowthWatch.causes(from: [old], to: [new, cache]).map(\.name) == ["macOS swap"])
        #expect(GrowthWatch.causes(from: [old, cache], to: [cache]).isEmpty)
        #expect(GrowthWatch.causes(from: [new], to: [old]).isEmpty)
        #expect(GrowthWatch.causes(from: [old.baseline], to: [new]) == [GrowthCause(name: "macOS swap", grew: 6_000 * mb)])
    }

    @Test func sizeChecksDisableCloudDownloadsAndRestoreTheCallingThreadsPolicy() throws {
        let home = URL(fileURLWithPath: "/private/tmp/Room-local-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appendingPathComponent("Library/Caches/Canvas")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let policy = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let original = getiopolicy_np(policy, IOPOL_SCOPE_THREAD)
        let seen = Mutex([Int32]())
        let check: @Sendable () -> Bool = {
            seen.withLock { $0.append(getiopolicy_np(policy, IOPOL_SCOPE_THREAD)) }
            return false
        }
        let deadline = Date().addingTimeInterval(30)
        let sizes = GrowthWatch.measure(home: home, index: InstalledFolderOwners([:]), deadline: deadline,
                                        isCancelled: check)
        #expect(sizes.count == 1)
        #expect(getiopolicy_np(policy, IOPOL_SCOPE_THREAD) == original)
        let single = FolderSizer.allocated(folder, deadline: deadline, isCancelled: check)
        #expect(single.complete)
        let policies = Set(seen.withLock { $0 })
        #expect(policies == [IOPOL_MATERIALIZE_DATALESS_FILES_OFF])
        #expect(getiopolicy_np(policy, IOPOL_SCOPE_THREAD) == original)
    }

    @Test func anUnsafeLabelCannotReachANotificationOrDisplaceARealCause() {
        let labels = ["Line\nOpen this now", "$(whoami)", "unrelated/path", "  ", "Status\u{202e}desrever"]
        let now = labels.enumerated().map { measured("path\($0.offset)", 3_000, app: nil, name: $0.element) }
        let before = [measured("valid", 100)]
        let causes = GrowthWatch.causes(from: before, to: now + [measured("valid", 1_500)])
        #expect(causes == [GrowthCause(name: "Canvas", grew: 1_400 * mb)])
    }

    @Test func keysCannotBeConfusedWithLegacyPaths() {
        let keys = (0..<1_024).map { SizedPlace.key("/Users/example/Caches/\($0)") }
        let pathLike = keys.filter { $0.hasPrefix("/") }
        #expect(pathLike.count == 0)
        let idempotent = keys.allSatisfy { key in
            let old = measured(key, 10, app: nil).baseline
            return old.baseline == old
        }
        #expect(idempotent)
    }

    @Test func aLimitedHistoryKeepsWholeFamiliesAndNeverClaimsAnOmittedFolderIsNew() {
        let before = [measured("c", 8_000), measured("s", 100), measured("a", 7_000, app: "other"),
                      measured("b", 1_000, app: "other"), measured("d", 50, app: nil)]
        let saved = GrowthWatch.baseline(before, limit: 3)
        #expect(Set(saved.map(\.id)) == ["c", "s", "d"])
        #expect(GrowthWatch.causes(from: saved, to: before, baselineLimited: true).isEmpty)
        let after = [measured("c", 10_000), measured("s", 100), measured("b", 8_000, app: "other")]
        #expect(GrowthWatch.causes(from: saved, to: after, baselineLimited: true) ==
            [GrowthCause(name: "Canvas", grew: 2_000 * mb)])
        #expect(GrowthWatch.causes(from: saved, to: after + [measured("e", 5_000)], baselineLimited: true).isEmpty)
    }

    @Test func fallingUnderOneGBStillMattersWhenTheGoalWasAlreadyMissed() {
        #expect(GrowthWatch.reason(before: 3_000 * mb, now: 650 * mb, floor: 50_000 * mb) == .belowFloor)
        #expect(GrowthWatch.reason(before: 900 * mb, now: 650 * mb, floor: 50_000 * mb) == nil)
        #expect(GrowthWatch.reason(before: 3_000 * mb, now: 2_500 * mb, floor: 50_000 * mb) == nil)
        #expect(GrowthWatch.reason(before: .max, now: .min, floor: 0) == nil)
    }
}
