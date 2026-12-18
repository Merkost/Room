import Foundation
import RoomCore
import Testing
@testable import RoomApp

@MainActor
struct RoomBuildReadinessTests {
    private let gb: Int64 = 1_000_000_000
    private let start = Date(timeIntervalSinceReferenceDate: 700_000_000)

    @Test func onlyGrowthTeachesWhatABuildNeeds() {
        #expect(RoomBuildReadiness.need(project: 3 * gb, shared: 2 * gb) == 5 * gb)
        #expect(RoomBuildReadiness.need(project: 3 * gb, shared: -1 * gb) == 3 * gb)
        #expect(RoomBuildReadiness.need(project: nil, shared: 2 * gb) == 2 * gb)
        #expect(RoomBuildReadiness.need(project: -2 * gb, shared: 0) == nil)
        #expect(RoomBuildReadiness.need(project: nil, shared: nil) == nil)
    }

    @Test func warnsOnlyWhenFreeSpaceNoLongerCoversTheLargestBuild() {
        let needs = [RoomBuildNeed(project: "/p/Room", bytes: 8 * gb, at: start),
                     RoomBuildNeed(project: "/p/Small", bytes: 2 * gb, at: start)]
        #expect(RoomBuildReadiness.warning(needs, free: 20 * gb) == nil)
        #expect(RoomBuildReadiness.warning(needs, free: 10 * gb) == nil)
        #expect(RoomBuildReadiness.warning(needs, free: 9 * gb)?.name == "Room")
        #expect(RoomBuildReadiness.warning(needs, free: 2 * gb)?.name == "Room")
        let line = RoomBuildReadiness.line(needs[0], free: 6 * gb, hidden: false)
        #expect(line == "Building Room last took 8 GB. 6 GB free.")
        #expect(!RoomBuildReadiness.line(needs[0], free: 6 * gb, hidden: true).contains("Room"))
    }

    @Test func theStoreKeepsTheLargerRecentReadingAndForgets() throws {
        let suite = "RoomBuildReadinessTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RoomBuildNeedStore(defaults: defaults)
        let project = URL(fileURLWithPath: "/p/Room", isDirectory: true)
        store.record(project: project, bytes: 8 * gb, now: start)
        store.record(project: project, bytes: 2 * gb, now: start.addingTimeInterval(86_400))
        #expect(store.needs(now: start).map(\.bytes) == [8 * gb])
        store.record(project: project, bytes: 3 * gb, now: start.addingTimeInterval(40 * 86_400))
        #expect(store.needs(now: start.addingTimeInterval(40 * 86_400)).map(\.bytes) == [3 * gb])
        #expect(store.needs(now: start.addingTimeInterval(200 * 86_400)).isEmpty)
        store.forget()
        #expect(RoomBuildNeedStore(defaults: defaults).needs(now: start).isEmpty)
    }

    @Test func footprintJoinsBuildsToolsAndShareableCopiesPerProject() {
        let folders = [RoomProjectFootprint.Folders(path: "/p/Room", name: "Room",
                                                    sizes: [.output: 4 * gb, .dependencies: 2 * gb], partial: false)]
        let tools = [RoomProjectFootprint.Tool(path: "/p/Room", name: "Room", title: "Xcode DerivedData",
                                               bytes: 3 * gb, sharedBy: 1, partial: false),
                     RoomProjectFootprint.Tool(path: "/p/Room/", name: "Room", title: "Gradle",
                                               bytes: gb, sharedBy: 3, partial: false),
                     RoomProjectFootprint.Tool(path: "/p/Room", name: "Room", title: "Gradle",
                                               bytes: gb, sharedBy: 1, partial: false),
                     RoomProjectFootprint.Tool(path: "/p/Other", name: "Other", title: "Gradle",
                                               bytes: gb, sharedBy: 3, partial: false)]
        let copies = [RoomProjectFootprint.Copy(project: "/p/Room", worktree: "/w/a", bytes: gb),
                      RoomProjectFootprint.Copy(project: "/p/Room", worktree: "/w/b", bytes: gb),
                      RoomProjectFootprint.Copy(project: "/p/Unknown", worktree: "/w/c", bytes: gb)]
        let rows = RoomProjectFootprint.make(folders: folders, tools: tools, copies: copies)
        #expect(rows.map(\.name) == ["Room", "Other"])
        #expect(rows[0].total == 11 * gb)
        #expect(rows[0].parts.map(\.title) == ["Builds", "Dependencies", "Xcode DerivedData", "Gradle"])
        #expect(rows[0].parts.last?.note == "Shared with 2 more")
        #expect(rows[0].parts.last?.bytes == 2 * gb)
        #expect(rows[0].shareLine == "2 worktrees could share 2 GB")
        #expect(rows[1].shareLine == nil)
    }

    #if !ROOM_APP_STORE
    @Test func growthSummarySaysWhenAndHowMuch() {
        let now = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let news = RoomGrowthNews(at: now.addingTimeInterval(-7200), free: 8 * gb, dropped: 16 * gb,
                                  causes: [GrowthCause(name: "Xcode build data", grew: 12 * gb)])
        let line = RoomGrowth.summary(news, now: now, hidden: false, format: RoomFormat.gb)
        #expect(line.hasPrefix("Free space fell by 16 GB "))
        #expect(line.hasSuffix(", to 8 GB."))
        #expect(!RoomGrowth.summary(news, now: now, hidden: true, format: RoomFormat.gb).contains("GB"))
    }
    #endif
}
