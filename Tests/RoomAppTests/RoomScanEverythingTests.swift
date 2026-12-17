import Foundation
import Testing
@testable import RoomApp

@Suite("Overview: scan everything") @MainActor
struct RoomScanEverythingTests {
    @MainActor private final class Engine {
        var reading = RoomScanEverything.Reading()
        var blocked: String?
        var starts = 0
        var stops = 0
        var source: RoomScanEverything.Source {
            .init(unavailable: { self.blocked },
                  start: { self.starts += 1; self.reading.running = true },
                  stop: { self.stops += 1; self.reading.running = false },
                  read: { _ in self.reading })
        }
    }

    @Test("One press starts every engine that can run, and says why the others cannot")
    func startsWhatCanRun() {
        let caches = Engine(), developer = Engine()
        developer.blocked = "Add a folder in Developer"
        let scan = RoomScanEverything()
        scan.sources = [.caches: caches.source, .developer: developer.source]

        scan.start()
        scan.start()

        #expect(caches.starts == 1 && developer.starts == 0)
        #expect(scan.isRunning)
        #expect(scan.tiles.map(\.state) == [.reading(fraction: nil), .skipped])
        #expect(scan.tiles.last?.detail == "Add a folder in Developer")
        #expect(RoomScanTile.progress(scan.tiles) == "0 of 2 scanned · 1 skipped")
    }

    @Test func choosingANarrowFolderDoesNotPromptAgainForHome() {
        let cache = Engine(), disk = Engine(), developer = Engine(), memory = Engine()
        cache.blocked = "Choose a folder"
        disk.blocked = "Choose Home"
        var d = disk.source
        d.needsAccess = { disk.blocked != nil }
        var c = cache.source
        c.needsAccess = { cache.blocked != nil }
        let scan = RoomScanEverything()
        scan.sources = [.caches: c, .disk: d, .developer: developer.source, .memory: memory.source]
        scan.start()
        developer.reading = .init(finished: true)
        memory.reading = .init(finished: true)
        scan.settle()
        scan.dismiss()
        #expect(RoomScanTile.progress(scan.tiles) == "2 scanned · 2 need folders")
        cache.blocked = nil
        d.unavailable = { nil }
        scan.sources[.disk] = d
        scan.retryIncomplete(afterChoosingFolders: true)
        #expect(cache.starts == 1 && disk.starts == 0)
        #expect(developer.starts == 1 && memory.starts == 1)
        cache.reading = .init(finished: true)
        scan.settle()
        #expect(scan.incomplete.map(\.id) == ["disk"])
        #expect(RoomScanTile.progress(scan.tiles) == "3 scanned · 1 needs a folder")
    }

    @Test func dismissingWhileRunningKeepsTrackingOutstandingSections() {
        let disk = Engine(), memory = Engine()
        let scan = RoomScanEverything()
        scan.sources = [.disk: disk.source, .memory: memory.source]
        scan.start()
        scan.dismiss()
        #expect(scan.isRunning && !scan.isPresented)
        disk.reading = .init(finished: true)
        memory.reading = .init(problem: "Couldn’t read memory")
        scan.settle()
        disk.reading = .init(running: true)
        #expect(!scan.isRunning)
        #expect(scan.incomplete.map(\.id) == ["memory"])
        #expect(RoomScanTile.progress(scan.tiles) == "1 scanned · 1 incomplete")
    }

    @Test func aStoppedEngineWithHeldDataStillCountsAsStopped() {
        let caches = Engine(), developer = Engine(), memory = Engine()
        let scan = RoomScanEverything()
        developer.blocked = "Choose a folder"
        scan.sources = [.caches: caches.source, .developer: developer.source, .memory: memory.source]
        scan.start()
        memory.reading = .init(finished: true)
        scan.settle()
        caches.reading.finished = true
        scan.stop()
        scan.settle()
        scan.dismiss()
        #expect(scan.tiles.map(\.state) == [.stopped, .skipped, .done])
        #expect(RoomScanTile.progress(scan.tiles) == "1 scanned · 1 skipped · 1 stopped")
    }

    @Test func retryOnlyStartsTheTwoSkippedScopesAfterDismissal() {
        let caches = Engine(), developer = Engine(), disk = Engine(), memory = Engine()
        let scan = RoomScanEverything()
        developer.blocked = "Add a folder in Developer"
        caches.blocked = "Choose a folder in Clean Up"
        scan.sources = [.caches: caches.source, .disk: disk.source, .developer: developer.source, .memory: memory.source]
        scan.start()
        memory.reading = .init(finished: true)
        disk.reading = .init(finished: true)
        scan.settle()
        scan.dismiss()
        #expect(scan.incomplete.map(\.title) == ["Caches", "Developer"])
        #expect(RoomScanTile.progress(scan.tiles) == "2 scanned · 2 skipped")
        developer.blocked = nil
        caches.blocked = nil
        scan.retryIncomplete()
        #expect(scan.isRunning)
        #expect(caches.starts == 1 && developer.starts == 1)
        #expect(memory.starts == 1 && disk.starts == 1)
        caches.reading = .init(finished: true)
        developer.reading = .init(finished: true)
        scan.settle()
        #expect(scan.incomplete.isEmpty)
        #expect(RoomScanTile.progress(scan.tiles) == "4 of 4 scanned")
    }

    @Test("Rooms fill only as far as the engine counted, and finish with its figure")
    func fillsFromCounts() {
        let caches = Engine()
        let scan = RoomScanEverything()
        scan.sources = [.caches: caches.source]
        scan.start()

        caches.reading.fraction = 0.5
        #expect(scan.tiles.first?.fill == 0.5)
        caches.reading = .init(finished: true, figure: "12 GB could go")
        #expect(scan.tiles.first?.state == .done)
        #expect(scan.tiles.first?.value == "12 GB could go")
        #expect(scan.tiles.first?.fill == 1)
        #expect(!scan.isRunning && scan.isPresented)
        scan.dismiss()
        #expect(!scan.isPresented)
    }

    @Test("Waiting on a folder panel keeps the scan open; declining it reads as not read")
    func waitsForThePerson() {
        let disk = Engine()
        let scan = RoomScanEverything()
        scan.sources = [.disk: disk.source]
        scan.start()

        disk.reading = .init(pending: true)
        #expect(scan.isRunning)
        #expect(scan.tiles.first?.detail == "Waiting for you")
        disk.reading = .init()
        #expect(!scan.isRunning)
        #expect(scan.tiles.first?.state == .skipped)
    }

    @Test("A finished room keeps its result, and the board puts itself away")
    func finishedRoomsStayFinished() async throws {
        let memory = Engine(), caches = Engine()
        let scan = RoomScanEverything()
        scan.sources = [.memory: memory.source, .caches: caches.source]
        scan.start()
        memory.reading = .init(finished: true, figure: "9 GB in use")
        scan.settle()

        memory.reading = .init(running: true)
        #expect(scan.tiles.last?.state == .done)
        #expect(scan.tiles.last?.value == "9 GB in use")
        scan.stop()
        #expect(memory.stops == 0 && caches.stops == 1)
        scan.settle()

        #expect(await RoomTestWait.until(timeout: .seconds(10)) { !scan.isPresented })
    }

    @Test("A read that came to nothing says why instead of showing a figure")
    func problemsAreNotDone() {
        let caches = Engine()
        let scan = RoomScanEverything()
        scan.sources = [.caches: caches.source]
        scan.start()
        caches.reading = .init(finished: true, problem: "Couldn’t read", figure: "All clear")

        #expect(scan.tiles.first?.state == .skipped)
        #expect(scan.tiles.first?.detail == "Couldn’t read")
        #expect(scan.tiles.first?.value == nil)
    }

    @Test("Stop stops only what is still running")
    func stopStopsRunningEngines() {
        let caches = Engine(), memory = Engine()
        let scan = RoomScanEverything()
        scan.sources = [.caches: caches.source, .memory: memory.source]
        scan.start()
        memory.reading = .init(finished: true)

        scan.stop()

        #expect(caches.stops == 1 && memory.stops == 0)
        #expect(scan.tiles.map(\.state) == [.stopped, .done])
        #expect(!scan.isRunning)
    }
}

@Suite("What Room couldn’t read")
struct RoomScanIssuesTests {
    @Test func placesWithOneReasonSayItOnce() {
        let groups = RoomScanIssuesSheet.Group.make([
            .init(place: URL(fileURLWithPath: "/a"), reason: "This folder could not be read: Operation not permitted."),
            .init(place: URL(fileURLWithPath: "/b"), reason: "This folder could not be read: Permission denied."),
            .init(place: URL(fileURLWithPath: "/c"), reason: "It changed while it was read."),
            .init(reason: "Swap usage could not be read."),
        ])
        #expect(groups.map(\.reason) == ["macOS keeps these closed", "It changed while it was read.", "Swap usage could not be read."])
        #expect(groups.map(\.places.count) == [2, 1, 0])
    }
}
