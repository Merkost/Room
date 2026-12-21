import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

@MainActor
struct RoomPreferredCopiesTests {
    @Test func copyReviewNamesDistinguishAllPairsWithoutExposingTheHomePath() {
        let root = URL(fileURLWithPath: "/Users/Example/Downloads", isDirectory: true)
        let names = ["First/Archive/Design/Poster.pdf", "First/Current/Design/Poster.pdf",
                     "Second/Archive/Design/Poster.pdf", "Second/Current/Design/Poster.pdf"]
        let files = names.map { root.appendingPathComponent($0) }
        let labels = RoomCopyOptions.reviewLabels(for: Set(files), root: root)
        #expect(files.compactMap { labels[$0] } == names)
        let pair = RoomCopyOptions.reviewLabels(for: Set(files.prefix(2)), root: root)
        #expect(pair[files[0]] == "Archive/Design/Poster.pdf")
        #expect(pair[files[1]] == "Current/Design/Poster.pdf")
        let siblings = [files[0], files[0].deletingLastPathComponent().appendingPathComponent("Poster copy.pdf")]
        let same = RoomCopyOptions.reviewLabels(for: Set(siblings), root: root)
        #expect(siblings.compactMap { same[$0] } == ["Design/Poster.pdf", "Design/Poster copy.pdf"])
    }

    @Test func findingACopyKeepsItsWholeGroupAndMakesHiddenSelectionsExplicit() async throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent("Downloads", isDirectory: true)
        for (index, paths) in [["Art/Café.pdf", "Print/Final.pdf"], ["Photos/2025.jpg", "Backup/Trip.jpg"]].enumerated() {
            for path in paths {
                let url = root.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(repeating: UInt8(index), count: 256 + index).write(to: url)
            }
        }
        let groups = await ExactCopyScanner.scan(in: root).groups
        #expect(groups.count == 2)
        let art = try #require(groups.first { $0.logicalBytes == 256 })
        let photos = try #require(groups.first { $0.logicalBytes == 257 })
        let match = await RoomCopySearch.find("  ART/cafe  ", in: groups, root: root)
        #expect(match.groups == [art])
        #expect(await RoomCopySearch.find("PRINT", in: groups, root: root).groups == [art])
        #expect(await RoomCopySearch.find("   ", in: groups, root: root).groups == groups)
        #expect(await RoomCopySearch.find(home.lastPathComponent, in: groups, root: root).groups.isEmpty)
        let none = await RoomCopySearch.find("Missing", in: groups, root: root)
        #expect(none.groups.isEmpty)
        let trash = RoomFolderTrashModel(home: home, directory: home.appendingPathComponent("receipts"))
        #if ROOM_APP_STORE
        let options = await RoomCopyOptions.make(groups: match.groups, root: root, trash: trash, protected: [])
        #expect(options.allowed.isEmpty && options.folders.isEmpty)
        #else
        var selection = RoomCopySelection()
        #expect(selection.feedback(outside: 0) == nil)
        for group in groups {
            selection.keep(group.files[0], in: group)
            selection.toggle(group.files[1], in: group)
        }
        #expect(match.outside(selection.selected) == 1)
        #expect(none.outside(selection.selected) == 2)
        #expect(selection.feedback(outside: 1)?.subtitle == "2 selected · 1 outside search")
        #expect(selection.feedback(outside: 1)?.action == "Review all 2")
        #expect(selection.selected == [art.files[1].url, photos.files[1].url])
        let review = try #require(await selection.review(groups: groups, trash: trash, protected: [], root: root))
        #expect(Set(review.requests.map(\.url)) == selection.selected)
        #expect(review.copyLabels.count == 4)
        for group in groups {
            for file in group.files {
                let label = try #require(review.copyLabels[file.url])
                #expect(label == file.url.deletingLastPathComponent().lastPathComponent + "/" + file.url.lastPathComponent)
            }
        }
        #expect(await selection.review(groups: match.groups, trash: trash, protected: []) == nil)
        selection.toggle(art.files[1], in: art)
        let hidden = selection.feedback(outside: match.outside(selection.selected))
        #expect(hidden?.subtitle == "1 selected outside search")
        #expect(hidden?.action == "Review 1 file")
        #expect(selection.feedback(outside: 0)?.action == "Review")
        #endif
    }

    @Test func preferenceOnlyChoosesUnambiguousEligibleKeepersAndNeverMovesOrTicks() async throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent("Downloads", isDirectory: true)
        let archive = root.appendingPathComponent("Archive", isDirectory: true)
        let current = root.appendingPathComponent("Current", isDirectory: true)
        for folder in [archive, current] {
            let sub = folder.appendingPathComponent("Design", isDirectory: true)
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            for (index, name) in ["Design/Poster.pdf", "Cover.jpg", "Paper.pdf"].enumerated() {
                try Data(repeating: UInt8(index + 1), count: 128 + index).write(to: folder.appendingPathComponent(name))
            }
        }
        try Data(repeating: 3, count: 130).write(to: archive.appendingPathComponent("Paper copy.pdf"))
        let report = await ExactCopyScanner.scan(in: root)
        #expect(report.groups.count == 3)
        let trash = RoomFolderTrashModel(home: home, directory: home.appendingPathComponent("receipts"))
        let held = await RoomCopyOptions.make(groups: report.groups, root: root, trash: trash,
                                              protected: [RoomProtectionPath(archive.path)])
        #expect(held.allowed.isEmpty)
        #expect(held.instructions.contains("Finder") && !held.instructions.contains("Keep"))
        #expect(held.folders.isEmpty)
        let available = await RoomCopyOptions.make(groups: report.groups, root: root, trash: trash, protected: [])
        var reads = 0
        let refreshed = await RoomCopyOptions.current(groups: report.groups, root: root, trash: trash) {
            reads += 1
            return reads == 1 ? [] : [RoomProtectionPath(archive.path)]
        }
        #expect(refreshed.allowed.isEmpty && refreshed.folders.isEmpty)
        #expect(refreshed.instructions == held.instructions)
        let poster = try #require(report.groups.first { $0.logicalBytes == 128 })
        let first = try #require(poster.files.first { $0.url.path.hasPrefix(archive.path + "/") })
        #expect(available.locations[first.url] == "Archive/Design")
        #if ROOM_APP_STORE
        #expect(available.allowed.isEmpty && available.folders.isEmpty)
        #expect(available.instructions.contains("Finder"))
        #else
        #expect(held.instructions.contains("protected"))
        #expect(held.finderReasons.isEmpty)
        let keepDesign = RoomProtectionPath(archive.appendingPathComponent("Design").path)
        let mixed = await RoomCopyOptions.make(groups: report.groups, root: root, trash: trash, protected: [keepDesign])
        #expect(mixed.instructions.contains("Keep"))
        #expect(mixed.finderReasons[poster.id]?.contains("protected") == true)
        #expect(mixed.finderReasons.count == 1)
        #expect(available.allowed.count == 7 && available.folders.contains(archive))
        #expect(available.instructions.contains("Keep"))
        let ambiguous = try #require(report.groups.first { $0.logicalBytes == 130 })
        let blocked = RoomProtectionPath(archive.appendingPathComponent("Paper copy.pdf").path)
        let protectedMatch = await RoomCopyOptions.make(groups: report.groups, root: root, trash: trash, protected: [blocked])
        var careful = RoomCopySelection()
        careful.prefer(archive, groups: report.groups, options: protectedMatch)
        #expect(careful.keeper(in: ambiguous) == nil)
        #expect(careful.keeper(in: poster) == first.url && careful.selected.isEmpty)
        careful.prefer(nil, groups: report.groups, options: protectedMatch)
        #expect(careful.keeper(in: poster) == nil)
        for folder in [archive, current] {
            let design = folder.appendingPathComponent("Design", isDirectory: true)
            careful.prefer(design, groups: report.groups, options: available)
            #expect(careful.preferenceLabel(in: available) == folder.lastPathComponent + "/Design")
        }
        let cover = try #require(report.groups.first { $0.logicalBytes == 129 })
        let currentCover = try #require(cover.files.first { $0.url.deletingLastPathComponent() == current })
        var selection = RoomCopySelection()
        selection.keep(currentCover, in: cover)
        selection.prefer(archive, groups: report.groups, options: available)
        #expect(selection.keeper(in: poster) == first.url)
        #expect(selection.keeper(in: cover) == currentCover.url)
        #expect(selection.keeper(in: ambiguous) == nil)
        #expect(selection.selected.isEmpty)
        let other = try #require(poster.files.first { $0.url != first.url })
        selection.toggle(other, in: poster)
        #expect(selection.selected == [other.url])
        #expect(await selection.review(groups: report.groups, trash: trash, protected: [RoomProtectionPath(archive.path)]) == nil)
        selection.prefer(current, groups: report.groups, options: available)
        #expect(selection.keeper(in: poster) == other.url && selection.selected.isEmpty)
        selection.keep(first, in: poster)
        selection.toggle(other, in: poster)
        selection.prefer(nil, groups: report.groups, options: available)
        #expect(selection.keeper(in: poster) == first.url)
        #expect(selection.selected == [other.url])
        #expect(selection.keeper(in: ambiguous) == nil)
        #expect(selection.keeper(in: cover) == currentCover.url)
        #expect(report.groups.flatMap(\.files).allSatisfy { FileManager.default.fileExists(atPath: $0.url.path) })
        #endif
    }
}
