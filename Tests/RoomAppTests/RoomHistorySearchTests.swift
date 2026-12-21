import AppKit
import SwiftUI
@testable import RoomCore
import Testing
@testable import RoomApp

struct RoomHistorySearchTests {
    private func item(_ path: String, state: RoomRestoreState?, source: String = "developer",
                      restored: Bool = false) -> RoomActivityItem {
        RoomActivityItem(name: (path as NSString).lastPathComponent, path: path, message: "",
                         isRestored: restored, canRestore: !restored && state != nil, bytes: 123,
                         source: source, restoreState: state)
    }

    private func receipt(_ details: [RoomActivityItem], id: UUID = UUID()) -> RoomActivity {
        RoomActivity(id: id, date: .now, bytes: 123, itemCount: details.count, restoredCount: 0,
                     errorCount: 0, canRestore: true, title: "Café, Maps and 3 more", details: details)
    }

    @Test func namesSourcesAndPathsMustMatchTheSameItem() async throws {
        let a = receipt([item("/Users/me/Studio/Café/Build", state: .ready), item("/Users/me/Maps/Build", state: .occupied)])
        let b = receipt([item("/Users/me/Studio/Café/Build", state: .putBack), item("/Users/me/Maps/archive.zip", state: .gone)])
        let index = RoomHistorySearch.Index()
        func search(_ text: String, in receipt: UUID? = nil, filter: RoomHistorySearch.Filter = .all) async throws -> [RoomHistorySearch.Group] {
            let query = RoomHistorySearch(text: text, receiptID: receipt, filter: filter, receipts: [a, b])
            return try #require(await index.matches(query)).groups
        }
        let both = try await search("  DeVeloper   cafe BUILD ")
        #expect(both.map(\.id) == [a.id, b.id])
        #expect(Set(both.map(\.id)).count == 2)
        #expect(try await search("~/studio/café", in: b.id) == [both[1]])
        #expect(try await search("build maps", filter: .recoverable).isEmpty)
        #expect(try await search("café maps").isEmpty)
        #expect(try await search("maps zip", filter: .emptied).count == 1)
        #expect(try await search("build", filter: .restored) == [both[1]])
        #expect(try await search(" \n", in: UUID()).isEmpty)
        let all = try await search(" \n")
        #expect(all.map { $0.rows.map(\.position) } == [[0, 1], [0, 1]])
        #expect(Set(all.flatMap(\.rows)).count == 4)
        #expect(both.flatMap(\.rows) == all.compactMap { $0.rows.first })
    }

    /// Lazy sections once dropped every row whose local position appeared in
    /// an earlier receipt. Exercise the rendered rows, including their actions.
    @MainActor @Test(.enabled(if: RoomTickHitTests.screenIsUsable))
    func sameNameInDifferentReceiptsHasDistinctRestoreButtons() async throws {
        _ = NSApplication.shared
        let records = ["Atlas", "Studio", "Archive"].map { project in
            let detail = item("/Users/Example/\(project)/Build.zip", state: .ready)
            var record = receipt([detail])
            record.originals = .folders([FolderTrashItem(originalPath: detail.path, trashPath: "/sample/\(project)",
                bytes: 123, device: 1, inode: 1, status: .trashed, message: nil)])
            return record
        }
        let find = RoomHistoryFindState()
        find.open()
        find.text = "Build"
        var chosen: [RoomRestorePlan] = []
        let results = RoomHistoryResults(model: RoomViewModel(), activity: records, find: find, busy: false) { chosen.append($0) }
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 640, height: 470),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let padding: CGFloat = 20
        let host = NSHostingView(rootView: results.padding(padding))
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderBack(nil)
        window.makeKey()
        defer { window.close() }

        let parents = Set(records.flatMap(\.details).map(\.parent))
        func visiblePaths(_ view: NSView) -> [String: NSRect] {
            if let path = view.accessibilityValue() as? String, parents.contains(path) {
                return [path: view.accessibilityFrame()]
            }
            return view.subviews.reduce(into: [:]) { result, child in
                result.merge(visiblePaths(child), uniquingKeysWith: { first, _ in first })
            }
        }

        for _ in 0..<120 where visiblePaths(host).count < records.count {
            try await Task.sleep(for: .milliseconds(25))
        }
        let frames = visiblePaths(host)
        try #require(Set(frames.keys) == parents)
        for record in records.reversed() {
            let detail = try #require(record.details.first)
            let frame = try #require(frames[detail.parent])
            // The top of the path sits beside the centre of the trailing action.
            let point = NSPoint(x: host.bounds.maxX - padding - 22, y: window.convertFromScreen(frame).maxY)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
            }
            #expect(chosen.last == record.restorePlan(for: detail))
        }
        #expect(chosen.map(\.id) == records.reversed().map(\.id))
    }

    @Test func recheckingTheSameReceiptRetiresOldResults() async throws {
        let index = RoomHistorySearch.Index()
        let id = UUID()
        let before = receipt([item("/work/Build", state: .ready)], id: id)
        let after = receipt([item("/work/Build", state: nil, restored: true)], id: id)
        let first = RoomHistorySearch(text: "build", receiptID: id, filter: .recoverable, receipts: [before])
        let next = RoomHistorySearch(text: "build", receiptID: id, filter: .recoverable, receipts: [after])
        #expect(first != next)
        #expect(await index.matches(first)?.count == 1)
        let updated = try #require(await index.matches(next))
        #expect(updated.groups.isEmpty && updated.filters == [.all, .restored])
        let renamed = receipt([item("/work/Other", state: .ready)], id: id)
        let replaced = RoomHistorySearch(text: "build", receiptID: id, filter: .recoverable, receipts: [renamed])
        #expect(await index.matches(replaced)?.groups.isEmpty == true)
    }

    @Test func failedRecoveryNeverSendsPeopleIntoCleanup() throws {
        for reason in RoomRestoreSkip.allCases {
            let outcome = RoomRestoreOutcome(restored: 0, skipped: [reason: 1])
            let alert = try #require(outcome.alert)
            #expect(alert.primary == .ok || alert.primary == .showInTrash)
            #expect(alert.title == "Couldn’t restore this item")
            #expect(outcome.toast == nil)
        }
        #expect(RoomRestoreOutcome(restored: 1, skipped: [:]).alert == nil)
        #expect(RoomRestoreOutcome(restored: 1, skipped: [.changed: 1]).toast?.contains("History") == true)
    }

    @Test func everyItemSaysWhatCanHappenNext() {
        let rows = [item("/ready", state: .ready), item("/permission", state: .needsAccess),
                    item("/occupied", state: .occupied), item("/lost", state: .unavailable),
                    item("/gone", state: .gone), item("/finder", state: .putBack),
                    item("/restored", state: nil, restored: true), item("/failed", state: nil)]
        #expect(rows.map(\.historyStatus) == ["In Trash", "Check access…", "Location in use", "Check Trash",
                                            "Emptied", "Restored", "Restored", "Not moved"])
        #expect(rows.filter(\.canRequestRestore).map(\.name) == ["ready", "permission"])
        #expect(rows.filter(\.canShowInTrash).map(\.name) == ["ready", "occupied"])
        #expect(rows.filter(RoomHistorySearch.Filter.waiting.includes).map(\.name) == ["ready", "occupied"])
        #expect(rows.filter(RoomHistorySearch.Filter.restored.includes).map(\.name) == ["finder", "restored"])
        #expect(rows.filter(RoomHistorySearch.Filter.unverified.includes).map(\.name) == ["permission", "occupied", "lost", "failed"])
        #expect(rows.filter(RoomHistorySearch.Filter.recoverable.includes).map(\.name) == ["ready", "permission"])
        #expect(rows.filter(RoomHistorySearch.Filter.emptied.includes).map(\.name) == ["gone"])
    }

    @Test func aSourceReadsAsTheScreenItCameFrom() {
        let names = ["diskMap", "cleanup", "caches", "developer", "somethingNew"]
            .map { item("/a", state: .ready, source: $0).sourceName }
        #expect(names == ["Disk Map", "Clean Up", "Clean Up", "Developer", "somethingNew"])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ROOM_BENCHMARK"] == "1"))
    func largeHistoryReusesTheIndexAcrossScopesAndCancelledQueries() async throws {
        let records = (0..<100).map { group in
            receipt((0..<500).map { n in
                item("/Users/test/Studio/Project-\(group)/Build-\(n).zip", state: n.isMultiple(of: 2) ? .ready : .putBack)
            })
        }
        let index = RoomHistorySearch.Index()
        func query(_ text: String, _ selection: UUID? = nil) -> RoomHistorySearch {
            RoomHistorySearch(text: text, receiptID: selection, filter: .all, receipts: records)
        }
        let warmStart = query("Project-5/ Build-44.zip", records[5].id)
        #expect(await index.matches(warmStart)?.count == 1)
        let interrupted = query("Build")
        let cancelled = Task { await index.matches(interrupted) }
        cancelled.cancel()
        _ = await cancelled.value
        let all = try #require(await index.matches(interrupted))
        #expect(all.count == 50_000 && all.groups.count == 100)
        let target = query("developer Build-380.zip Project-53/")
        let start = ContinuousClock.now
        let focused = try #require(await index.matches(target))
        let elapsed = start.duration(to: .now)
        #expect(focused.groups.map(\.id) == [records[53].id])
        #expect(focused.groups.first?.rows.map(\.position) == [380])
        let restored = RoomHistorySearch(text: "Build", receiptID: nil, filter: .restored, receipts: records)
        #expect(await index.matches(restored)?.count == 25_000)
        print("History search · 50,000 items · 3 terms · \(elapsed)")
    }

    @Test @MainActor func broadeningKeepsTheWordsAndClosingClearsPrivateContext() {
        let find = RoomHistoryFindState()
        find.open(receiptID: UUID(), filter: .restored)
        find.text = "Client export"
        find.allReceipts()
        #expect(find.text == "Client export" && find.filter == .all && find.receiptID == nil)
        find.open(receiptID: UUID(), filter: .unverified)
        find.text = "Private"
        find.close()
        #expect(!find.isOpen && find.text.isEmpty && find.receiptID == nil && find.filter == .all)
    }
}
