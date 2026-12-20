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
        let here: (String) -> UInt64? = { _ in 7 }
        #expect(RoomBuildReadiness.warning(needs, free: 20 * gb, device: 7, deviceOf: here) == nil)
        #expect(RoomBuildReadiness.warning(needs, free: 10 * gb, device: 7, deviceOf: here) == nil)
        #expect(RoomBuildReadiness.warning(needs, free: 9 * gb, device: 7, deviceOf: here)?.name == "Room")
        #expect(RoomBuildReadiness.warning(needs, free: 2 * gb, device: 7, deviceOf: here)?.name == "Room")
        // A project on another disk, or one since deleted, says nothing about this disk.
        #expect(RoomBuildReadiness.warning(needs, free: 2 * gb, device: 8, deviceOf: here) == nil)
        #expect(RoomBuildReadiness.warning(needs, free: 2 * gb, device: 7, deviceOf: { $0 == "/p/Small" ? 7 : nil })?.name == "Small")
        // A disk Room could not identify says nothing either.
        #expect(RoomBuildReadiness.warning(needs, free: 2 * gb, device: nil, deviceOf: here) == nil)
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
                                                    sizes: [.output: 4 * gb, .dependencies: 2 * gb], partial: false),
                       RoomProjectFootprint.Folders(path: "/p/Room/", name: "Room",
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
        #expect(rows[0].parts.last?.note == "Partly shared")
        #expect(rows[0].parts.last?.bytes == 2 * gb)
        #expect(rows[0].shareLine == "2 worktrees could share 2 GB")
        #expect(rows[1].shareLine == nil)
        // Two versions both shared, with different neighbours, are shared, not partly shared.
        var footprint = rows[1]
        footprint.add(.init(title: "Gradle", bytes: gb, note: "Shared with 1 more"))
        #expect(footprint.parts.first { $0.title == "Gradle" }?.note == "Shared")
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

    @Test func makeRoomAsksForTheBuildAndItsMarginInWholeGB() {
        let need = RoomBuildNeed(project: "/p/Room", bytes: 8_200_000_000, at: start)
        #expect(RoomBuildReadiness.wanted(need) == 11 * gb)
        #expect(RoomBuildReadiness.wanted(RoomBuildNeed(project: "/p/S", bytes: 2 * gb, at: start)) == 3 * gb)
    }

    @Test func aBuildThatNoLongerFitsIsSaidOnceADay() {
        #expect(RoomBuildReadiness.shouldAlert(lastAlerted: nil, now: start))
        #expect(!RoomBuildReadiness.shouldAlert(lastAlerted: start, now: start.addingTimeInterval(23 * 3600)))
        #expect(RoomBuildReadiness.shouldAlert(lastAlerted: start, now: start.addingTimeInterval(24 * 3600)))
        let need = RoomBuildNeed(project: "/p/Room", bytes: 8 * gb, at: start)
        #expect(RoomBuildReadiness.alert(need, free: 6 * gb, hidden: false).title == "The next Room build may not fit")
        let hidden = RoomBuildReadiness.alert(need, free: 6 * gb, hidden: true)
        #expect(!hidden.title.contains("Room build") && !hidden.body.contains("GB"))
    }

    #if !ROOM_APP_STORE
    @Test func growthAlertsAlsoWarnBeforeABuildRunsOutOfRoom() async throws {
        let suite = "RoomBuildAlerts-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: RoomGrowthScheduler.enabledKey)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = RoomStateWriter(store: RoomStateStore(directory: directory), debounce: .zero)
        final class Box { var posted: [String] = []; var time: Date; init(time: Date) { self.time = time } }
        let box = Box(time: start)
        let project = directory.appendingPathComponent("Room", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let needs = [RoomBuildNeed(project: project.path, bytes: 8 * gb, at: start)]
        let scheduler = RoomGrowthScheduler(defaults: defaults, writer: writer, requestPermission: { true },
                                            readCapacity: { nil }, measure: { [] },
                                            post: { _, _ in Issue.record("Build notices have their own id") },
                                            postBuild: { title, _ in box.posted.append(title) }, now: { box.time },
                                            buildNeeds: { needs })
        func sample(_ free: Int64) -> RoomVolumeCapacity? {
            RoomVolumeCapacity(capacityBytes: 500 * gb, freeBytes: free, volumeID: "disk",
                               device: RoomBuildReadiness.projectDevice(project.path))
        }
        scheduler.checkBuildRoom(try #require(sample(40 * gb)))
        scheduler.checkBuildRoom(try #require(sample(6 * gb)))
        scheduler.checkBuildRoom(try #require(sample(5 * gb)))
        for _ in 0..<20 where box.posted.count < 1 { await Task.yield() }
        #expect(box.posted == ["The next Room build may not fit"])
        #expect(scheduler.buildWanted == RoomBuildReadiness.wanted(needs[0]))
        // After a relaunch nothing is in memory; the amount comes from what is free now.
        let relaunched = RoomGrowthScheduler(defaults: defaults, writer: writer, requestPermission: { true },
                                             readCapacity: { sample(5 * gb) }, measure: { [] },
                                             post: { _, _ in }, postBuild: { _, _ in }, buildNeeds: { needs })
        #expect(relaunched.buildWanted == nil)
        #expect(relaunched.wantedForBuildNow() == RoomBuildReadiness.wanted(needs[0]))
        box.time = start.addingTimeInterval(25 * 3600)
        scheduler.checkBuildRoom(try #require(sample(5 * gb)))
        for _ in 0..<20 where box.posted.count < 2 { await Task.yield() }
        #expect(box.posted.count == 2)
        scheduler.forget()
        #expect(defaults.dictionary(forKey: RoomGrowthScheduler.buildAlertsKey) == nil)
    }
    #endif

    @Test func makeRoomResumesWithTheExactOriginalGoalAndRemeasuresTheGap() throws {
        func disk(_ free: Int64, volume: String = "home", device: UInt64 = 2) throws -> RoomVolumeCapacity {
            try #require(RoomVolumeCapacity(capacityBytes: 500 * gb, freeBytes: free, volumeID: volume, device: device))
        }
        let start = try disk(12 * gb)
        let goal = try #require(RoomSpacePlanGoal(disk: start, mode: .additional, requestedBytes: 3 * gb,
                                                  keepDependencies: true))
        let request = RoomSpacePlanRequest.resume(goal)
        #expect(request.previousGoal?.keepDependencies == true)
        for available in [12 * gb, 12 * gb + 400_000_000, 15 * gb, 16 * gb] {
            let current = try disk(available)
            let opening = try #require(request.opening(on: current, remembered: 32 * gb, mode: .additional, goal: nil))
            #expect(opening.mode == .freeSpace)
            #expect(opening.amount == 15 * gb)
            #expect(opening.mode.needed(opening.amount, free: available) == max(0, 15 * gb - available))
        }
        let other = try disk(12 * gb, volume: "away")
        let remounted = try disk(12 * gb, device: 3)
        for changed in [nil, other, remounted] {
            #expect(request.opening(on: changed, remembered: 0, mode: .additional, goal: nil) == nil)
        }
    }

    @Test func alreadySatisfiedRequestsShowDoneAndLargeGoalsKeepTheirSize() throws {
        let disk = try #require(RoomVolumeCapacity(capacityBytes: 900 * gb, freeBytes: 12 * gb, volumeID: "home", device: 2))
        for amount in [gb, 12 * gb, 30 * gb, 600 * gb] {
            let request = RoomSpacePlanRequest.free(amount)
            let opening = try #require(request.opening(on: disk, remembered: 7 * gb, mode: .additional, goal: nil))
            #expect(opening.amount == amount && opening.mode == .freeSpace)
            let plan = RoomMakeRoomPlan.plan(from: [], target: opening.amount, disk: disk, mode: opening.mode)
            let action = RoomMakeRoomSheet.Status.needsScan(chooseFolder: false).action(for: plan)
            #expect(action == (amount <= disk.freeBytes ? .done : .scan(chooseFolder: false)))
        }
        let normal = RoomSpacePlanRequest.standard.opening(on: disk, remembered: 7 * gb, mode: .additional, goal: nil)
        #expect(normal == .init(amount: 7 * gb, mode: .additional))
    }
}
