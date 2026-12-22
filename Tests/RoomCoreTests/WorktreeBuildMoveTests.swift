#if !ROOM_APP_STORE
import Darwin
import Foundation
import Synchronization
import Testing
@testable import RoomCore

@Suite("Worktree build move")
struct WorktreeBuildMoveTests {
    private static let unchecked = "Room could not check this folder, so it stays."
    private static let gone = "It no longer looks like build output, so it stays."
    private static let busy = "Something is using it now, so it stays."
    private static let written = "Something wrote to it in the last hour, so it stays."
    private static let checkout = "It holds a Git checkout, so it stays."
    private static let archive = "It holds an Xcode archive, so it stays."
    private static let changed = "The folder changed since the review. It stays."
    /// Late enough that what a test has just written is free to go.
    private static func later() -> Date { Date().addingTimeInterval(7_200) }

    /// Children that hold files open. Ended whatever happens.
    private final class Readers: Sendable {
        private let running = Mutex<[Process]>([])

        func open(_ file: URL) throws {
            let tail = Process()
            tail.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
            tail.arguments = ["-f", file.path]
            tail.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
            let printed = Pipe()
            tail.standardOutput = printed
            try tail.run()
            running.withLock { $0.append(tail) }
            // tail prints the file only once it has it open.
            _ = printed.fileHandleForReading.availableData
        }

        func end() {
            for process in running.withLock({ $0 }) {
                process.terminate()
                // Not waitUntilExit, which can miss the exit on a test's thread and never return.
                for _ in 0..<500 where process.isRunning { usleep(10_000) }
            }
        }
    }

    /// A committed Node project whose worktrees ignore the folders these tests fill.
    private func project() async throws -> WorktreeFixture {
        let fixture = WorktreeFixture()
        try await fixture.start()
        try fixture.write("package.json", in: fixture.project)
        try fixture.write("src/main.js", in: fixture.project)
        try await fixture.ignore(["node_modules/", ".env"])
        return fixture
    }

    private func worktree(_ name: String, _ fixture: WorktreeFixture) async throws -> URL {
        let tree = try await fixture.addWorktree(".t3/worktrees/shop/\(name)", branch: name)
        try fixture.write("node_modules/pkg/index.js", in: tree)
        return tree
    }

    private func engine(_ fixture: WorktreeFixture, records: URL? = nil,
                        during: @escaping @Sendable (URL) throws -> Void = { _ in }) throws -> FolderTrashEngine {
        let trash = fixture.home.appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        return FolderTrashEngine(home: fixture.home,
            directory: records ?? fixture.home.appendingPathComponent("Records", isDirectory: true),
            trash: { source in
                try during(source)
                let destination = trash.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.moveItem(at: source, to: destination)
                return destination
            }, now: { Self.later() }, environment: [:])
    }

    private func plain(_ url: URL) throws -> FolderTrashRequest {
        let id = try #require(FolderTrashEngine.identity(of: url))
        return FolderTrashRequest(url: url, bytes: 1_000, device: id.device, inode: id.inode)
    }

    private func request(_ tree: URL, _ fixture: WorktreeFixture,
                         _ name: String = "node_modules") throws -> FolderTrashRequest {
        var request = try plain(tree.appendingPathComponent(name, isDirectory: true))
        request.worktree = WorktreeOrigin(tree: tree, repository: fixture.project)
        return request
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func setDate(_ date: Date, _ url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    @Test func provedIdleBuildsMoveAndComeBack() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let alpha = try await worktree("alpha", fixture)
        let beta = try await worktree("beta", fixture)
        try fixture.write("node_modules/pkg/.env", in: alpha, Data("inside".utf8))
        try fixture.write(".env", in: alpha, Data("own".utf8))
        try fixture.write("notes.txt", in: alpha)
        let status = try await fixture.git(["status", "--porcelain"], in: alpha)
        let engine = try engine(fixture)

        let receipt = try await engine.move([request(alpha, fixture), request(beta, fixture)], origin: "developer")

        #expect(receipt.items.map(\.status) == [.trashed, .trashed])
        #expect(receipt.items.map(\.message) == [nil, nil])
        #expect(!exists(alpha.appendingPathComponent("node_modules")))
        #expect(!exists(beta.appendingPathComponent("node_modules")))
        #expect(try Data(contentsOf: alpha.appendingPathComponent(".env")) == Data("own".utf8))
        #expect(try await fixture.git(["status", "--porcelain"], in: alpha) == status)

        let restored = try #require(await engine.restore(receiptID: receipt.id))

        #expect(restored.items.map(\.status) == [.restored, .restored])
        #expect(try Data(contentsOf: alpha.appendingPathComponent("node_modules/pkg/.env")) == Data("inside".utf8))
        #expect(exists(beta.appendingPathComponent("node_modules/pkg/index.js")))
        #expect(try await fixture.git(["status", "--porcelain"], in: alpha) == status)
    }

    @Test func eachReasonKeepsTheFolderAndTheOthersStillMove() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let readers = Readers()
        defer { readers.end() }
        var trees: [String: URL] = [:]
        let names = ["busy", "written", "unignored", "unproved", "unlinked", "checkout", "archive", "nogit", "nowalk",
                     "good"]
        for name in names { trees[name] = try await worktree(name, fixture) }
        func tree(_ name: String) throws -> URL { try #require(trees[name]) }
        let requests = try names.map { try request(tree($0), fixture) }

        try readers.open(tree("busy").appendingPathComponent("src/main.js"))
        try setDate(Self.later().addingTimeInterval(-60),
                    tree("written").appendingPathComponent("node_modules/pkg/index.js"))
        try fixture.write(".gitignore", in: tree("unignored"), Data(".env\n".utf8))
        try FileManager.default.removeItem(at: tree("unproved").appendingPathComponent("package.json"))
        try FileManager.default.removeItem(at: tree("unlinked").appendingPathComponent(".git"))
        try fixture.write("node_modules/pkg/.git/HEAD", in: tree("checkout"))
        try fixture.write("node_modules/App.xcarchive/Info.plist", in: tree("archive"))
        let admin = try #require(LinkedWorktree(tree("nogit"), home: fixture.home)).admin
        try Data("not an index".utf8).write(to: admin.appendingPathComponent("index"))
        let closed = try tree("nowalk").appendingPathComponent("node_modules/pkg")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: closed.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: closed.path) }

        let receipt = try await engine(fixture).move(requests)

        #expect(receipt.items.map(\.message) == [Self.busy, Self.written, Self.gone, Self.gone, Self.gone,
                                                 Self.checkout, Self.archive, Self.unchecked, Self.unchecked, nil])
        #expect(receipt.items.map(\.status) == Array(repeating: .failed, count: 9) + [.trashed])
        for name in names {
            #expect(try exists(tree(name).appendingPathComponent("node_modules")) == (name != "good"))
        }
    }

    @Test func aBuildNoLongerIgnoredStays() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let edited = try await worktree("edited", fixture)
        let committed = try await worktree("committed", fixture)
        let good = try await worktree("good", fixture)
        let requests = try [edited, committed, good].map { try request($0, fixture) }
        try fixture.write(".gitignore", in: edited, Data(".env\n".utf8))
        try await fixture.git(["add", "--force", "node_modules/pkg/index.js"], in: committed)
        try await fixture.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                               "commit", "-m", "Keep a patched package"], in: committed)

        let receipt = try await engine(fixture).move(requests)

        #expect(receipt.items.map(\.status) == [.failed, .failed, .trashed])
        #expect(receipt.items.map(\.message) == [Self.gone, Self.gone, nil])
        #expect(exists(edited.appendingPathComponent("node_modules/pkg/index.js")))
        #expect(exists(committed.appendingPathComponent("node_modules/pkg/index.js")))
    }

    @Test func aWorktreeReplacedByAnotherWithItsNameMovesNothing() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let tree = try await worktree("alpha", fixture)
        let reviewed = try request(tree, fixture)
        try await fixture.git(["worktree", "remove", "--force", tree.path], in: fixture.project)
        try await fixture.git(["worktree", "add", "-b", "again", tree.path], in: fixture.project)
        try fixture.write("node_modules/pkg/index.js", in: tree)

        let receipt = try await engine(fixture).move([reviewed])

        #expect(receipt.items.map(\.message) == [Self.changed])
        #expect(receipt.movedCount == 0)
        #expect(exists(tree.appendingPathComponent("node_modules/pkg/index.js")))
    }

    @Test func aWorktreeThatBecomesBusyHalfwayKeepsTheRest() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let readers = Readers()
        defer { readers.end() }
        let alpha = try await worktree("alpha", fixture)
        let beta = try await worktree("beta", fixture)
        let file = beta.appendingPathComponent("src/main.js")
        let engine = try engine(fixture, during: { _ in try readers.open(file) })

        let receipt = try await engine.move([request(alpha, fixture), request(beta, fixture)])

        #expect(receipt.items.map(\.status) == [.trashed, .failed])
        #expect(receipt.items.map(\.message) == [nil, Self.busy])
        #expect(exists(beta.appendingPathComponent("node_modules")))
    }

    @Test func theOldDoorStaysShut() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let tree = try await worktree("alpha", fixture)
        let url = tree.appendingPathComponent("node_modules", isDirectory: true)
        let id = try #require(FolderTrashEngine.identity(of: url))
        let old = FolderTrashRequest(url: url, bytes: 1, device: id.device, inode: id.inode, project: tree)

        let receipt = try await engine(fixture).move([old])

        #expect(receipt.items.map(\.message) == ["Room will not move hidden folders"])
        #expect(exists(url))
    }

    /// A worktree's request goes through its own checks or none: nothing else it carries can open another way.
    @Test func aWorktreeRequestWithAnythingElseIsRefused() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let tree = try await worktree("alpha", fixture)
        let url = tree.appendingPathComponent("node_modules", isDirectory: true)
        let id = try #require(FolderTrashEngine.identity(of: url))
        let stamp = try #require(FolderTrashEngine.stamp(of: url))
        var requests = [
            FolderTrashRequest(url: url, bytes: 1, device: id.device, inode: id.inode, project: tree),
            FolderTrashRequest(url: url, bytes: 1, device: id.device, inode: id.inode, offer: .untouched),
            FolderTrashRequest(url: url, bytes: 1, device: id.device, inode: id.inode, expectedStamp: stamp),
        ]
        var scanned = try plain(url)
        scanned.scannedIdentity = FileIdentity.scanRoot(url)
        requests.append(scanned)
        for index in requests.indices {
            requests[index].worktree = WorktreeOrigin(tree: tree, repository: fixture.project)
        }

        let receipt = try await engine(fixture).move(requests)

        #expect(receipt.items.map(\.message) == Array(repeating: Self.unchecked, count: 4))
        #expect(exists(url))
    }

    @Test func onlyAProvedFolderOfThatVeryWorktreeGoes() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let tree = try await worktree("alpha", fixture)
        let other = try await worktree("beta", fixture)
        let elsewhere = try await fixture.addWorktree("Code/alpha", branch: "elsewhere")
        try fixture.write("node_modules/pkg/index.js", in: elsewhere)
        let build = tree.appendingPathComponent("node_modules", isDirectory: true)

        var wrongRepository = try request(tree, fixture)
        wrongRepository.worktree = WorktreeOrigin(tree: tree, repository: other)
        var itself = try plain(tree)
        itself.worktree = WorktreeOrigin(tree: tree, repository: fixture.project)
        var outside = try plain(other.appendingPathComponent("node_modules"))
        outside.worktree = WorktreeOrigin(tree: tree, repository: fixture.project)
        let requests = try [wrongRepository, itself, outside,
                            request(tree, fixture, "node_modules/pkg"), request(tree, fixture, "src"),
                            request(tree, fixture, "src/../node_modules"), request(elsewhere, fixture)]

        let receipt = try await engine(fixture).move(requests)

        #expect(receipt.items.map(\.message) == [Self.gone, Self.gone, Self.gone, Self.gone, Self.gone,
                                                 Self.gone, Self.gone])
        #expect(receipt.movedCount == 0)
        #expect(exists(build) && exists(other.appendingPathComponent("node_modules")))
    }

    @Test func aBuildSwappedForALinkStays() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let tree = try await worktree("alpha", fixture)
        let other = try await worktree("beta", fixture)
        let reviewed = try request(tree, fixture)
        let build = tree.appendingPathComponent("node_modules")
        let target = other.appendingPathComponent("node_modules")
        try FileManager.default.removeItem(at: build)
        try FileManager.default.createSymbolicLink(at: build, withDestinationURL: target)

        let receipt = try await engine(fixture).move([reviewed])

        #expect(receipt.items.map(\.message) == [Self.gone])
        #expect(exists(target.appendingPathComponent("pkg/index.js")) && exists(build))
    }

    @Test func aBuildThatHoldsRoomsRecordsStays() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let tree = try await worktree("alpha", fixture)
        let records = tree.appendingPathComponent("node_modules/Records", isDirectory: true)
        let engine = try engine(fixture, records: records)

        let receipt = try await engine.move([request(tree, fixture)])

        #expect(receipt.items.map(\.message) == ["Room keeps its own records here."])
        #expect(exists(tree.appendingPathComponent("node_modules/pkg/index.js")))
    }

    @Test func anotherReceiptCanBeRestoredWhileGitIsAsked() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let alpha = try await worktree("alpha", fixture)
        // Several, so that the move waits often enough for the other calls to get in on a busy Mac.
        var later: [URL] = []
        for name in ["beta", "gamma", "delta", "omega"] { later.append(try await worktree(name, fixture)) }
        let restoredFirst = Mutex(false)
        let engine = try engine(fixture, during: { source in
            if source.path.hasSuffix("/omega/node_modules") {
                let back = FileManager.default.fileExists(atPath: alpha.appendingPathComponent("node_modules").path)
                restoredFirst.withLock { $0 = back }
            }
        })
        let first = try await engine.move([request(alpha, fixture)])
        #expect(first.movedCount == 1)
        let records = fixture.home.appendingPathComponent("Records").path
        let second = try later.map { try request($0, fixture) }

        async let moving = engine.move(second)
        // The new receipt is on disk before Git is asked.
        while try FileManager.default.contentsOfDirectory(atPath: records).count < 2 {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await engine.history().map(\.id) == [first.id])
        let restored = try #require(await engine.restore(receiptID: first.id))
        let receipt = try await moving

        #expect(restoredFirst.withLock { $0 }, "the restore ran while the move was waiting")
        #expect(restored.items.map(\.status) == [.restored])
        #expect(receipt.items.map(\.status) == Array(repeating: .trashed, count: 4))
        let saved = await engine.history()
        #expect(Set(saved.map(\.id)) == [first.id, receipt.id])
        #expect(saved.first { $0.id == first.id }?.items.map(\.status) == [.restored])
        #expect(saved.first { $0.id == receipt.id }?.items.map(\.status) == Array(repeating: .trashed, count: 4))
    }

    /// Room can run from a build inside a worktree, and must not move itself.
    @Test func roomsOwnProgramMakesItsFolderBusy() throws {
        var program = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(getpid(), &program, UInt32(program.count))
        try #require(length > 0)
        let folder = URL(fileURLWithPath: String(decoding: program.prefix(Int(length)), as: UTF8.self))
            .deletingLastPathComponent()
        let tree = URL(fileURLWithPath: folder.path, isDirectory: true)

        let activity = try #require(CopyShareActivity(stop: .init(), tracking: [tree], scope: .otherApps))

        #expect(activity.isUsed(tree))
    }

    /// Scans and Quick Look open files in worktrees.
    @Test func roomsOwnOpenFilesDoNotMakeAWorktreeBusy() async throws {
        let fixture = try await project()
        defer { fixture.remove() }
        let tree = try await worktree("alpha", fixture)
        let file = try FileHandle(forReadingFrom: tree.appendingPathComponent("src/main.js"))
        defer { try? file.close() }

        let receipt = try await engine(fixture).move([request(tree, fixture)])

        #expect(receipt.items.map(\.status) == [.trashed])
    }
}
#endif

#if ROOM_APP_STORE
import Foundation
import Testing
@testable import RoomCore

@Suite("Worktree build move")
struct WorktreeBuildMoveStoreTests {
    @Test func aWorktreeRequestIsRefused() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RoomWorktree-\(UUID())", isDirectory: true).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let tree = root.appendingPathComponent("home/Project", isDirectory: true)
        let build = tree.appendingPathComponent("node_modules", isDirectory: true)
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        let id = try #require(FolderTrashEngine.identity(of: build))
        var request = FolderTrashRequest(url: build, bytes: 1, device: id.device, inode: id.inode)
        request.worktree = WorktreeOrigin(tree: tree, repository: tree)
        let engine = FolderTrashEngine(home: root.appendingPathComponent("home"),
            directory: root.appendingPathComponent("receipts"), trash: { _ in throw CocoaError(.fileWriteUnknown) })

        let receipt = try await engine.move([request])

        #expect(receipt.items.map(\.message) == ["Room could not check this folder, so it stays."])
        #expect(FileManager.default.fileExists(atPath: build.path))
    }
}
#endif
