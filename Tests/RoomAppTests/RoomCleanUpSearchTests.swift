import AppKit
import SwiftUI
import RoomCore
import Testing
@testable import RoomApp

@MainActor
struct RoomCleanUpSearchTests {
    @Test(.enabled(if: RoomTickHitTests.screenIsUsable))
    func escapeDismissesTheReviewBeforeFindAndRestoresTyping() async throws {
        _ = NSApplication.shared
        let report = UUID()
        let find = RoomCleanUpFindState()
        find.open(report)
        find.text = "Café"
        let review = Review()
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 540, height: 320),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = NSHostingView(rootView: FindPanel(find: find, review: review))
        window.orderBack(nil)
        window.makeKey()
        defer { window.close() }

        func waitFor(_ ready: () -> Bool) async throws {
            for _ in 0..<120 where !ready() { try await Task.sleep(for: .milliseconds(25)) }
            try #require(ready())
        }
        func escape() throws {
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
            if !window.performKeyEquivalent(with: key) { window.sendEvent(key) }
        }

        try await waitFor { window.firstResponder is NSTextView }
        review.showing = true
        try await waitFor { !(window.firstResponder is NSTextView) }
        try escape()
        try await waitFor { !review.showing && window.firstResponder is NSTextView }
        #expect(find.isOpen(for: report, hide: .off) && find.text == "Café")
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("Studio", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try await waitFor { find.text == "Studio" }
        try escape()
        try await waitFor { !find.isOpen(for: report, hide: .off) }
    }

    @Observable @MainActor fileprivate final class Review {
        var showing = false
    }

    private struct FindPanel: View {
        let find: RoomCleanUpFindState
        let review: Review

        var body: some View {
            RoomCleanUpFindField(find: find, covered: review.showing)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .roomSheetOverlay(isPresented: review.showing, animated: false) {
                    Button("Cancel") { review.showing = false }.keyboardShortcut(.cancelAction)
                }
        }
    }

    private func item(_ id: String, name: String, chosen: Int64, found: Bool = false) -> RoomCleanUpItem {
        RoomCleanUpItem(id: id, part: .caches, name: name, note: "", url: nil, bytes: 90,
                        goingBytes: chosen, kind: .apps, isFound: found)
    }

    private func entry(_ name: String, bytes: Int64) -> RoomCleanupCandidate {
        RoomCleanupCandidate(id: UUID(), name: name, url: URL(fileURLWithPath: "/Users/test/Library/Caches/Studio/" + name),
                             bytes: bytes, identity: nil, fingerprint: nil, scannedDevice: nil)
    }

    @Test func wordsCanCrossLabelsAndRespectAccentsWithoutNeedingAParticularOrder() async throws {
        let records = [RoomCleanUpSearch.Record(id: "safe", fields: ["Café Tools", "Safe to remove"]),
                       .init(id: "recent", fields: ["Café Tools", "Used recently"]),
                       .init(id: "held", fields: ["Studio", "Room leaves these"])]
        let scope = RoomCleanUpSearch(records: records)
        let one = try #require(await scope.find("  ReCeNt    cafe \n"))
        #expect(one.rows == ["recent"])
        let both = try #require(await scope.find("Tools CAFE"))
        #expect(both.rows == ["safe", "recent"])
        let held = try #require(await scope.find("leaves STUDIO"))
        #expect(held.rows == ["held"])
        #expect(await scope.find("  \n") == nil)
        let empty = try #require(await scope.find("nowhere"))
        #expect(empty.count == 0)
    }

    @Test func ordinaryWordsDoNotMatchTheSharedParentOfEveryFolder() async throws {
        let base = "/Users/test/Studio Projects/Library/Caches"
        let scope = RoomCleanUpSearch(records: [
            .init(id: "first", fields: ["Project Library"], path: base + "/Project Library"),
            .init(id: "other", fields: ["Weather"], path: base + "/Weather"),
            .init(id: "app", fields: ["Website"], entries: [
                .init(id: UUID(), name: "index", url: URL(fileURLWithPath: base + "/Website/index"),
                      bytes: 3, identity: nil, fingerprint: nil, scannedDevice: nil)])
        ])
        let name = try #require(await scope.find("Project Library"))
        #expect(name.count == 1 && name.rows == ["first"])
        let path = try #require(await scope.find("~/Library/Caches/Weather"))
        #expect(path.count == 1 && path.rows == ["other"])
        let child = try #require(await scope.find("Website/index"))
        #expect(child.rows.isEmpty && child.entries.first?.entry.name == "index")
        #expect(child.entries.first?.subtitle == "Website")
    }

    @Test func aFolderInACombinedSourceShowsOnlyThatFoldersEntries() async throws {
        let a = entry("0a/1f/download", bytes: 250)
        let b = entry("5c/e2/download", bytes: 150)
        let paths = [a, b].map { $0.url.deletingLastPathComponent().path }.joined(separator: "\n")
        let scope = RoomCleanUpSearch(records: [.init(id: "npm", fields: ["Verified npm downloads", "Safe to remove"],
                                                     path: paths, entries: [a, b])])
        let first = try #require(await scope.find("0a/1f"))
        #expect(first.rows.isEmpty && first.entries.map(\.id) == [a.id])
        #expect(first.entries.first?.subtitle == "Verified npm downloads · 0a/1f")
        let chosen = [item("npm", name: "Downloads", chosen: 400)]
        #expect(first.chosenOutside(chosen) { _, _ in true } == 150)
        let root = try #require(await scope.find("npm ~/Library/Caches/Studio/"))
        #expect(root.rows.isEmpty && root.entries.map(\.id) == [a.id, b.id])
        let group = try #require(await scope.find("npm"))
        #expect(group.rows == ["npm"] && group.entries.isEmpty)
    }

    @Test func aSubtitleNeverHidesAMoreSpecificFileMatch() async throws {
        let single = entry("WebKit data.pkg", bytes: 25)
        let group = RoomCleanUpSearch.Record(id: "xcode", fields: ["Xcode", "Caches"],
                                             entries: [single, entry("Café Studio", bytes: 50)],
                                             detail: "Derived build data and indexes")
        let scope = RoomCleanUpSearch(records: [group])
        let query = try #require(await scope.find("Xcode DATA"))
        #expect(query.rows.isEmpty && query.entries.map(\.id) == [single.id])
        let descriptive = try #require(await scope.find("derived indexes"))
        #expect(descriptive.rows == ["xcode"] && descriptive.entries.isEmpty)
    }

    @Test func aFileMatchIsNeverACheckboxForTheWholeSource() async throws {
        let matching = entry("Café.sqlite", bytes: 25)
        let twin = entry("two/Café.sqlite", bytes: 15)
        let unrelated = entry("other", bytes: 50)
        let scope = RoomCleanUpSearch(records: [
            .init(id: "source", fields: ["Studio", "Safe to remove"], entries: [matching, twin, unrelated]),
            .init(id: "recent:source", fields: ["Studio", "Used recently"], entries: [entry("old.log", bytes: 8)])
        ])
        let hits = try #require(await scope.find("studio cafe.SQL"))
        #expect(hits.rows.isEmpty)
        #expect(hits.entries.map(\.entry.id) == [matching.id, twin.id])
        #expect(hits.entries.allSatisfy { $0.key == "source" })
        let subset = try #require(await scope.find("two/cafe"))
        #expect(subset.entries.map(\.entry.id) == [twin.id])
        let parent = try #require(await scope.find("studio"))
        #expect(parent.entries.isEmpty && parent.rows == ["source", "recent:source"])
        let recent = try #require(await scope.find("old.log"))
        #expect(recent.entries.map(\.key) == ["recent:source"])
    }

    @Test func outsideCountsOnlyChosenBytesAndNeverDoubleCountsAParentAndItsMatches() async throws {
        let file = entry("cached icons", bytes: 25)
        let other = entry("cached state", bytes: 40)
        let scope = RoomCleanUpSearch(records: [
            .init(id: "source", fields: ["Studio"], entries: [file, other]),
            .init(id: "found:/other", fields: ["Other cached data"])
        ])
        let full = [item("source", name: "Studio", chosen: 60),
                    item("found:/other", name: "Other", chosen: 20, found: true),
                    item("extra", name: "Extra", chosen: 15)]
        let hits = try #require(await scope.find("cached"))
        #expect(hits.count == 3)
        #expect(hits.chosenOutside(full) { $0 == file.id && $1 == "source" } == 50)
        let parent = try #require(await scope.find("Studio"))
        #expect(parent.chosenOutside(full) { _, _ in true } == 35)
        let none = try #require(await scope.find("missing"))
        #expect(none.chosenOutside(full) { _, _ in true } == 95)
    }

    @Test func resultsRetainHeldRowsWithoutTurningThemIntoChoices() async throws {
        let url = URL(fileURLWithPath: "/sample/Preferences", isDirectory: true)
        let held = RoomFoundRow(item: .init(url: url, place: .appCaches, name: "Preferences",
                                           bytes: 40, files: 1, reason: nil),
                               category: .appData, tickable: false, hold: .folder(.appData))
        let groups = [RoomFoundGroup(category: nil, rows: [held])]
        let scope = RoomCleanUpSearch(records: [.init(id: RoomCleanUpModel.foundID(held.id), fields: [held.item.name])])
        let matches = try #require(await scope.find("pref"))
        #expect(matches.groups(in: groups) == groups)
        #expect(RoomFoundSelection.available(in: matches.groups(in: groups)).isEmpty)
        #expect(RoomCleanUpList.sum([Int64.max, 1, -1]) == Int64.max)
    }

    @Test func aGroupedTileOpensOnlyItsMembersAndKeepsAllOtherTicks() async throws {
        let sample = (0..<18).map { item("p\($0)", name: "Studio", chosen: $0 == 0 ? 50 : 12) }
        let report = UUID()
        let find = RoomCleanUpFindState()
        let all = RoomCleanUpSearch(records: sample.map {
            .init(id: $0.id, fields: [$0.name], entries: [entry($0.id + ".dmg", bytes: 12)])
        })
        let stage = RoomCleanUpStage.make(items: sample, mode: .rooms, size: .init(width: 900, height: 400), now: Date())
        find.open(report, only: stage.extraIDs)
        #expect(find.isOpen(for: report, hide: .off))
        let members = find.scope(in: all)
        let initial = try #require(find.initialRows(in: members))
        #expect(initial.rows == Set((12..<18).map { "p\($0)" }))
        #expect(initial.chosenOutside(sample) { _, _ in true } == 182)
        let inside = try #require(await members.find("p14.dmg"))
        #expect(inside.entries.map(\.key) == ["p14"])
        let outside = try #require(await members.find("p1.dmg"))
        #expect(outside.count == 0)
        find.text = "p1.dmg"
        find.searchAll()
        #expect(find.text == "p1.dmg" && !find.inGroup)
        let widened = try #require(await find.scope(in: all).find(find.text))
        #expect(widened.entries.map(\.key) == ["p1"])
        find.open(report, only: stage.extraIDs)
        find.text = "work"
        find.showAll()
        #expect(find.text.isEmpty && find.initialRows(in: all) == nil && find.scope(in: all) == all)
        #expect(find.isOpen(for: report, hide: .off))
    }

    @Test func aGroupCannotResurrectMissingPlacesOrFollowANewReport() throws {
        let report = UUID()
        let find = RoomCleanUpFindState()
        find.open(report, only: ["old", "current"])
        let changed = RoomCleanUpSearch(records: [.init(id: "elsewhere", fields: ["Shared"]),
                                                   .init(id: "current", fields: ["Shared"])])
        let result = try #require(find.initialRows(in: find.scope(in: changed)))
        #expect(result.rows == ["current"])
        find.text = "Sensitive"
        find.open(UUID())
        #expect(find.initialRows(in: changed) == nil && find.text.isEmpty)
        find.open(report, only: ["old"])
        find.close()
        #expect(find.initialRows(in: changed) == nil)
    }

    @Test func hidingPeekingOrChangingReportsCannotBringBackAQuery() {
        let id = UUID()
        let find = RoomCleanUpFindState()
        find.open(id)
        find.text = "Private project"
        #expect(find.isOpen(for: id, hide: .off))
        #expect(!find.isOpen(for: id, hide: .init(isOn: true, isPeeking: true)))
        #expect(!find.isOpen(for: id, hide: .init(isOn: true)))
        #expect(!find.isOpen(for: UUID(), hide: .off))
        #expect(!find.isOpen(for: nil, hide: .off))
        find.close()
        #expect(find.text.isEmpty && !find.isOpen(for: id, hide: .off))
        find.open(id)
        #expect(find.text.isEmpty)
    }

    @Test func aWarmSearchCannotReturnOldItemsOrConfuseNamesWithFullPaths() async throws {
        let index = RoomCleanUpSearch.Index()
        let first = RoomCleanUpSearch(records: [.init(id: "source", fields: ["Storage"], entries: [entry("Café.bin", bytes: 12)])])
        let changed = RoomCleanUpSearch(records: [.init(id: "source", fields: ["Storage"], entries: [entry("New.bin", bytes: 20)])])
        await index.prepare(first)
        let file = try #require(await first.find("CAFE", using: index))
        #expect(file.count == 1)
        let path = try #require(await first.find("Studio/Caf", using: index))
        #expect(path.entries == file.entries)
        let parent = try #require(await first.find("Studio", using: index))
        #expect(parent.count == 0)
        let old = try #require(await changed.find("cafe", using: index))
        #expect(old.count == 0)
        let new = try #require(await changed.find("ＮＥＷ", using: index))
        #expect(new.entries.first?.entry.name == "New.bin")
    }

    @Test func newEntriesWithTheSameNameNeverBorrowTheOldSelection() async throws {
        let index = RoomCleanUpSearch.Index()
        let original = entry("Photo.png", bytes: 12)
        let replacement = entry("Photo.png", bytes: 12)
        let first = RoomCleanUpSearch(records: [.init(id: "photos", fields: ["Library"], entries: [original])])
        let second = RoomCleanUpSearch(records: [.init(id: "photos", fields: ["Library"], entries: [replacement])])
        await index.prepare(first)
        let result = try #require(await second.find("photo", using: index))
        #expect(result.entries.map(\.id) == [replacement.id])
        let items = [item("photos", name: "Library", chosen: 20)]
        // Only the old entry was ticked: the replacement with the same name is not covered by that choice.
        #expect(result.chosenOutside(items) { id, _ in id == original.id } == 20)
        #expect(result.chosenOutside(items) { id, _ in id == replacement.id } == 8)
    }

    @Test func aCancelledLookupNeverPublishesPartOfAnAnswer() async {
        let scope = RoomCleanUpSearch(records: [.init(id: "a", fields: ["Studio"])])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await scope.find("Studio")
        }
        #expect(await task.value == nil)
    }
}
