import Darwin
import Foundation
import Synchronization
import Testing
@testable import RoomCore

@Suite(.serialized)
struct DiskReadInFullTests {
    @Test func linksAndLeftOutFoldersDoNotCountAgainstAHome() async throws {
        let home = try Home()
        defer { home.remove() }
        try home.write("Projects/app/data.bin")
        try FileManager.default.createSymbolicLink(at: home.url("Projects/link"), withDestinationURL: home.url("Projects/app"))
        try home.write("Library/Containers/x")
        try home.write("Pictures/a")
        try home.write("Music/b")

        let result = await home.tree()
        #expect(result.tree.readInFull == true)
        #expect(result.tree.isPartial, "the old mark keeps its meaning")
        #expect(!result.report.lostRoot)
        #expect(result.tree.descendant(at: "Projects")?.readInFull == true)
        #expect(result.tree.descendant(at: "Projects/app/data.bin")?.readInFull == true)
        #expect(result.tree.descendant(at: "Library")?.readInFull == true)
        #expect(result.tree.descendant(at: "Library/Containers")?.readInFull == false)
        #expect(result.tree.descendant(at: "Pictures")?.readInFull == false)
    }

    @Test func anUnreadableFolderMarksEverythingAboveItAndNothingBeside() async throws {
        let home = try Home()
        defer { home.remove() }
        try home.write("Library/Mail/inbox")
        try home.write("Library/Developer/build.o")
        try #require(chmod(home.url("Library/Mail").path, 0) == 0)
        defer { _ = chmod(home.url("Library/Mail").path, 0o700) }

        let tree = await home.tree().tree
        #expect(tree.readInFull == false)
        #expect(tree.descendant(at: "Library")?.readInFull == false)
        #expect(tree.descendant(at: "Library/Mail")?.readInFull == false)
        #expect(tree.descendant(at: "Library/Developer")?.readInFull == true)
    }

    @Test func aStoppedScanIsNotReadInFull() async throws {
        let home = try Home()
        defer { home.remove() }
        try home.fill("folder", files: 200)

        let task = Task {
            await DiskMapEngine(progressInterval: 0).scanTree(url: home.root) { progress in
                if progress.visitedFiles > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        let result = await task.value
        #expect(result.report.cancelled)
        #expect(!result.report.lostRoot)
        #expect(result.tree.readInFull == false)
        #expect(result.tree.descendant(at: "folder")?.readInFull == false)
    }

    @Test func itemsGoneBeforeRoomGetsToThemDoNotCount() async throws {
        let home = try Home()
        defer { home.remove() }
        try home.fill("folder", files: 200)

        let result = await home.tree(onceReading: {
            for index in 0..<200 { try? FileManager.default.removeItem(at: home.url("folder/file-\(index)")) }
        })
        #expect(result.report.issues.contains { $0.message.hasPrefix("This item could not be inspected") })
        #expect(result.tree.readInFull == true)
        #expect(result.tree.descendant(at: "folder")?.readInFull == true)
    }

    @Test func aFolderHoldingEveryNameOfALinkedFileIsReadInFull() async throws {
        let home = try Home()
        defer { home.remove() }
        try home.write("project/target/debug/lib")
        try home.link("project/target/debug/lib", as: "project/target/release/lib")

        let tree = await home.tree().tree
        for path in ["", "project", "project/target"] { #expect(tree.descendant(at: path)?.readInFull == true) }
        for path in ["project/target/debug", "project/target/release", "project/target/debug/lib",
                     "project/target/release/lib"] {
            #expect(tree.descendant(at: path)?.readInFull == false)
        }
    }

    @Test func foldersSharingALinkedFileAreNotReadInFullButTheirParentIs() async throws {
        let home = try Home()
        defer { home.remove() }
        try home.write("pair/one/lib")
        try home.link("pair/one/lib", as: "pair/two/lib")

        let result = await home.tree()
        #expect(result.tree.readInFull == true)
        #expect(result.tree.descendant(at: "pair")?.readInFull == true)
        #expect(result.tree.descendant(at: "pair/one")?.readInFull == false)
        #expect(result.tree.descendant(at: "pair/two")?.readInFull == false)
    }

    @Test func aNameOutsideTheScannedFolderMarksEveryFolderAboveTheFile() async throws {
        let home = try Home()
        defer { home.remove() }
        try home.write("a/b/lib")
        try home.write("beside/plain")
        try FileManager.default.linkItem(at: home.url("a/b/lib"), to: home.base.appendingPathComponent("outside"))

        let result = await home.tree()
        for path in ["", "a", "a/b", "a/b/lib"] { #expect(result.tree.descendant(at: path)?.readInFull == false) }
        #expect(result.tree.descendant(at: "beside")?.readInFull == true)
        #expect(!result.report.lostRoot)
        #expect(result.report.unreadableItemCount == 0)
        #expect(!result.tree.isPartial)
    }

    @Test func aFolderHoldingTwoOfThreeNamesIsNotReadInFull() async throws {
        let home = try Home()
        defer { home.remove() }
        try home.write("one/lib")
        try home.link("one/lib", as: "one/again")
        try home.link("one/lib", as: "two/lib")

        let tree = await home.tree().tree
        #expect(tree.readInFull == true)
        #expect(tree.descendant(at: "one")?.readInFull == false)
        #expect(tree.descendant(at: "two")?.readInFull == false)
    }

    @Test func aMissingRootIsLost() async throws {
        let home = try Home()
        defer { home.remove() }
        let result = await DiskMapEngine().scanTree(url: home.url("nowhere"))
        #expect(result.report.lostRoot)
        #expect(result.tree.readInFull == false)
    }

    @Test func aRootThatCannotBeListedOrNamedIsLost() async throws {
        let home = try Home()
        defer { home.remove() }
        try #require(chmod(home.root.path, 0) == 0)
        defer { _ = chmod(home.root.path, 0o700) }
        #expect(await DiskMapEngine().scan(url: home.root).lostRoot)
        #expect(await DiskMapEngine().scan(url: try #require(URL(string: "https://example.com/folder"))).lostRoot)
    }

    @Test func aSwappedRootIsLost() async throws {
        let home = try Home()
        defer { home.remove() }
        try home.fill("", files: 200)

        let result = await home.tree(onceReading: {
            try? FileManager.default.moveItem(at: home.root, to: home.base.appendingPathComponent("moved"))
            try? FileManager.default.createDirectory(at: home.root, withIntermediateDirectories: false)
        })
        #expect(result.report.lostRoot)
        #expect(result.tree.readInFull == false)
    }

    @Test func writingIntoTheRootDuringTheScanIsNotLosingIt() async throws {
        let home = try Home()
        defer { home.remove() }
        try home.fill("", files: 200)

        let result = await home.tree(onceReading: { try? home.write("late") })
        #expect(result.report.issues.contains { $0.message.hasPrefix("The selected folder changed") })
        #expect(!result.report.lostRoot)
        #expect(result.tree.readInFull == true)
    }

    @Test(arguments: [
        (before: true, fresh: false, root: false, folder: false),
        (before: false, fresh: true, root: false, folder: true),
        (before: nil, fresh: true, root: nil, folder: true),
    ] as [(before: Bool?, fresh: Bool, root: Bool?, folder: Bool)])
    func aSpliceKeepsTheWorseMarkAndNeverInventsOne(before: Bool?, fresh: Bool, root: Bool?, folder: Bool) throws {
        let tree = node("root", mark: before, children: [node("a", mark: before)])
        let result = try #require(RoomTreeSplice.replace(in: tree, at: "a", with: node("a", mark: fresh)))
        #expect(result.readInFull == root)
        #expect(result.descendant(at: "a")?.readInFull == folder)
    }

    /// A full scan leaves that folder out again, so the folders above must not be compared with its bytes in them.
    @Test func splicingIntoALeftOutFolderMarksTheFoldersAbove() throws {
        let tree = node("root", mark: true, children: [node("a", mark: false)])
        let result = try #require(RoomTreeSplice.replace(in: tree, at: "a", with: node("a", mark: true)))
        #expect(result.readInFull == false)
        #expect(result.descendant(at: "a")?.readInFull == true)
    }

    @Test(arguments: [(true, true), (false, false), (nil, false)] as [(Bool?, Bool)])
    func aReusedFolderPassesItsMarkOn(mark: Bool?, parent: Bool) {
        var builder = RoomTreeBuilder(rootName: "root")
        builder.reuse(node("a", mark: mark))
        #expect(builder.finish().readInFull == parent)
    }

    @Test func mapsSavedBefore150DecodeWithoutTheMark() throws {
        let saved = Data("""
        {"name":"Home","relativePath":"","allocatedBytes":0,"fileCount":0,"kindBytes":{},"isPartial":false,\
        "isDirectory":true,"children":[]}
        """.utf8)
        #expect(try JSONDecoder().decode(RoomTreeNode.self, from: saved).readInFull == nil)
    }

    private func node(_ name: String, mark: Bool?, children: [RoomTreeNode] = []) -> RoomTreeNode {
        var node = RoomTreeNode(name: name, relativePath: name == "root" ? "" : name, allocatedBytes: 0, fileCount: 0,
            kindBytes: [:], isPartial: false, isDirectory: true, children: children, other: nil)
        node.readInFull = mark
        return node
    }
}

private struct Home: Sendable {
    let base = URL(fileURLWithPath: "/private/tmp/RoomReadInFull-\(UUID().uuidString)", isDirectory: true)
    var root: URL { base.appendingPathComponent("home", isDirectory: true) }

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: base) }

    func url(_ path: String) -> URL { root.appendingPathComponent(path) }

    func write(_ path: String) throws {
        let file = url(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x5A, count: 4_096).write(to: file)
    }

    func link(_ path: String, as other: String) throws {
        try FileManager.default.createDirectory(at: url(other).deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: url(path), to: url(other))
    }

    func fill(_ folder: String, files: Int) throws {
        for index in 0..<files { try write(folder.isEmpty ? "file-\(index)" : "\(folder)/file-\(index)") }
    }

    /// `onceReading` runs on the scan thread, once, after the root is open and a first file is measured.
    func tree(onceReading: (@Sendable () -> Void)? = nil) async -> DiskTreeReport {
        let policy = DiskScanPolicy(skipApplicationContainers: true,
                                    separatelyMappedFolders: [url("Pictures"), url("Music")])
        guard let onceReading else { return await DiskMapEngine().scanTree(url: root, policy: policy) }
        let acted = Mutex(false)
        return await DiskMapEngine(progressInterval: 0).scanTree(url: root, policy: policy) { progress in
            guard progress.visitedFiles > 0,
                  !acted.withLock({ value in defer { value = true }; return value }) else { return }
            onceReading()
        }
    }
}
