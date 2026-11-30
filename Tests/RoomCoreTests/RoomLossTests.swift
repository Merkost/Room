import Foundation
import Testing
@testable import RoomCore

/// What is lost if something goes, and how Room knows.
struct RoomLossTests {
    private func subject(_ name: String, place: FolderPlace = .appCaches, path: String? = nil,
                         marks: Set<FolderMark> = []) -> FolderSubject {
        FolderSubject(name: name, path: path ?? "~/Library/Caches/\(name)", place: place, marks: marks)
    }

    private func words(_ kind: FolderKind, _ regenerates: FolderRegenerates, fromModel: Bool = true) -> FolderDescription {
        FolderDescription(kind: kind, regenerates: regenerates, certainty: .possibly, fromModel: fromModel)
    }

    @Test func whatComesBackSaysHow() {
        #expect(RoomLossLabel.of(words(.cache, .yes), subject("thing")).loss == .rebuilds)
        #expect(RoomLossLabel.of(words(.buildOutput, .yes), subject("thing")).loss == .rebuilds)
        #expect(RoomLossLabel.of(words(.downloads, .yes), subject("thing")).loss == .downloadsAgain)
        #expect(RoomLossLabel.of(words(.models, .yes), subject("thing")).loss == .downloadsAgain)
    }

    @Test func logsAndAppStateAreGoneForGoodAndDoubtIsSaidAsDoubt() {
        #expect(RoomLossLabel.of(words(.logs, .no), subject("thing", place: .logs)).loss == .goneForGood)
        #expect(RoomLossLabel.of(words(.appState, .no), subject("thing")).loss == .goneForGood)
        #expect(RoomLossLabel.of(words(.userData, .no), subject("thing")).loss == .goneForGood)
        #expect(RoomLossLabel.of(words(.cache, .unsure), subject("thing")) == RoomLossLabel(loss: .unknown))
        #expect(RoomLossLabel.of(nil, subject("thing")) == RoomLossLabel(loss: .unknown))
        var partial = subject("thing")
        partial.isPartial = true
        #expect(RoomLossLabel.of(words(.cache, .yes), partial).loss == .unknown, "part of it was never read")
    }

    @Test func theProofIsWhatRoomCheckedNotWhatTheModelSaid() {
        #expect(RoomLossLabel.of(words(.cache, .yes, fromModel: false), subject("uv")).proof == .rule)
        #expect(RoomLossLabel.of(words(.cache, .yes), subject("thing", marks: [.cacheTag])).proof == .cacheTag)
        #expect(RoomLossLabel.of(words(.cache, .yes), subject("thing", marks: [.noBackup])).proof == .notBackedUp)
        #expect(RoomLossLabel.of(words(.cache, .yes), subject("thing")).proof == .cacheFolder)
        #expect(RoomLossLabel.of(words(.appState, .no), subject("thing", place: .mapped, path: "~/Work/thing")).proof == .guess)
        #expect(RoomLossLabel.of(words(.logs, .no), subject("thing", place: .logs, path: "~/Library/Logs/thing")).proof == .rule)
    }

    @Test func theLineReadsAsOneThought() {
        #expect(RoomLossLabel(loss: .rebuilds, proof: .rule).line == "Rebuilds itself · Room’s rule")
        #expect(RoomLossLabel(loss: .unknown).line == "Not known what’s lost")
    }

    @Test func aRulesLabelSaysItIsRoomsOwnAndAnAppsCacheSaysWhereItSits() {
        #expect(RoomLossLabel.ofRule("npm") == RoomLossLabel(loss: .downloadsAgain, proof: .rule))
        // Its own wording admits some apps keep offline downloads there, so the label is the costlier of the two.
        #expect(RoomLossLabel.ofRule("appcache:com.example.app") == RoomLossLabel(loss: .downloadsAgain, proof: .cacheFolder))
        #expect(RoomLossLabel.ofRule("something-new") == RoomLossLabel(loss: .unknown))
    }

    /// Cheapest to lose first, which is the order a plan offers things in.
    @Test func lossesHaveAnOrder() {
        #expect(RoomLoss.allCases.sorted() == [.rebuilds, .downloadsAgain, .goneForGood, .unknown])
    }

    @Test func theStoreEditionsRulesSayWhatIsLostToo() throws {
        let home = try physicalHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let movable = CacheConfiguration.store(approvedFolders: [home], userHome: home).roots.filter {
            if case .allowed = $0.cleanupPolicy { return true }
            return false
        }
        #expect(movable.count > 30)
        let unlabelled = movable.map(\.id).filter { RoomLoss.ofRule($0) == .unknown }
        #expect(unlabelled.isEmpty, "\(unlabelled)")
    }

    /// Every rule that may move something says what is lost. A new rule without a label fails here.
    @Test func everyCleanupRuleSaysWhatIsLost() throws {
        let home = try physicalHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let configuration = CacheConfiguration.addingSmartSources(
            to: CacheConfiguration.addingAdditionalSources(to: .addingDeepSources(to: .standard(home: home)), environment: [:]),
            installedApps: [])
        let movable = configuration.roots.filter {
            if case .allowed = $0.cleanupPolicy { return true }
            return false
        }
        #expect(movable.count > 40, "the catalogue really was built: \(movable.count)")
        let unlabelled = movable.map(\.id).filter { RoomLoss.ofRule($0) == .unknown }
        #expect(unlabelled.isEmpty, "\(unlabelled)")
    }

    /// The catalogue refuses a home reached through a link, which the usual temporary folder is.
    private func physicalHome() throws -> URL {
        let home = URL(fileURLWithPath: "/private/tmp/room-loss-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    @Test func rulesSayWhatTheirOwnWordsSay() {
        #expect(RoomLoss.ofRule("xcode-derived") == .rebuilds)
        #expect(RoomLoss.ofRule("npm") == .downloadsAgain)
        #expect(RoomLoss.ofRule("codex-logs") == .goneForGood)
        #expect(RoomLoss.ofRule("claude-shell-snapshots") == .goneForGood)
        #expect(RoomLoss.ofRule("jetbrains-idea2026-caches") == .rebuilds)
        #expect(RoomLoss.ofRule("appcache:com.example.app") == .unknown, "an app's own cache folder has no rule of Room's")
        #expect(RoomLoss.ofRule("something-new") == .unknown)
    }
}
