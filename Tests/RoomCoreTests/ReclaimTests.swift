import Darwin
import Foundation
import Testing
@testable import RoomCore

struct ReclaimTests {
    @Test func aPlainFilesPrivateBytesEqualItsAllocation() throws {
        try withDirectory { root in
            let file = try writeFile(in: root)
            let allocated = try allocatedBytes(file)
            #expect(allocated > 0)
            #expect(Reclaim.privateBytes(of: file) == allocated)
            #expect(Reclaim.estimate(file, limit: 1) == .init(allocated: allocated, comesBackNow: allocated, complete: true))
        }
    }

    @Test func anAPFSCloneKeepsTheBlocksOfBothFiles() throws {
        try withDirectory { root in
            let file = try writeFile(in: root)
            let clone = root.appendingPathComponent("clone")
            try #require(clonefile(file.path, clone.path, 0) == 0)
            let allocation = try allocatedBytes(file)
            #expect(try allocatedBytes(clone) == allocation)
            let originalPrivate = try #require(Reclaim.privateBytes(of: file))
            let clonePrivate = try #require(Reclaim.privateBytes(of: clone))
            #expect(originalPrivate <= 4096)
            #expect(clonePrivate <= 4096)
        }
    }

    @Test func anOutsideHardLinkKeepsTheBlocksUntilAllNamesAreInside() throws {
        try withDirectory { root in
            let folder = root.appendingPathComponent("chosen", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let file = try writeFile(in: folder)
            let outside = root.appendingPathComponent("other")
            try #require(link(file.path, outside.path) == 0)
            let allocated = try allocatedBytes(file)
            #expect(Reclaim.estimate(file, limit: 1) == .init(allocated: allocated, comesBackNow: 0, complete: true))
            #expect(Reclaim.estimate(folder, limit: 10) == .init(allocated: allocated, comesBackNow: 0, complete: true))
            #expect(Reclaim.estimate(root, limit: 10) == .init(allocated: allocated, comesBackNow: allocated, complete: true))
        }
    }

    @Test func unsupportedVolumesHaveNoEstimate() throws {
        try withDirectory { root in
            let file = try writeFile(in: root)
            #expect(Reclaim.estimate(file, limit: 1, privateBytes: { _, _ in nil }) == nil)
            #expect(Reclaim.estimate(root, limit: 10, privateBytes: { _, _ in nil }) == nil)
        }
    }

    @Test func aFolderScanIsBoundedAndDoesNotFollowLinks() throws {
        try withDirectory { root in
            let exterior = try writeFile(in: root)
            let folder = root.appendingPathComponent("chosen", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let inside = try writeFile(in: folder)
            let linkedFile = folder.appendingPathComponent("linked-file")
            let linkedDirectory = folder.appendingPathComponent("linked-directory")
            try #require(symlink(exterior.path, linkedFile.path) == 0)
            try #require(symlink(root.path, linkedDirectory.path) == 0)
            let allocated = try allocatedBytes(inside)
            #expect(Reclaim.privateBytes(of: linkedFile) == nil)
            #expect(Reclaim.privateBytes(of: linkedDirectory) == nil)
            #expect(Reclaim.estimate(folder, limit: 10) == .init(allocated: allocated, comesBackNow: allocated, complete: true))
            #expect(Reclaim.estimate(folder, limit: 1)?.complete == false)
        }
    }

    @Test func aCancelledEstimateDoesNotReturnAFigure() async {
        let worker = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return Reclaim.estimate(FileManager.default.temporaryDirectory, limit: 10)
        }
        #expect(await worker.value == nil)
    }

    @Test func aRootWithASymlinkAncestorIsRejected() throws {
        try withDirectory { root in
            let real = root.appendingPathComponent("real", isDirectory: true)
            try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
            let file = try writeFile(in: real)
            let alias = root.appendingPathComponent("alias", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)
            let throughLink = alias.appendingPathComponent(file.lastPathComponent)
            #expect(Reclaim.privateBytes(of: throughLink) == nil)
            #expect(Reclaim.estimate(throughLink, limit: 10) == nil)
        }
    }

    @Test func deepTraversalKeepsMeasuringItsOtherBranches() throws {
        try withDirectory { root in
            let file = try writeFile(in: root)
            let allocated = try allocatedBytes(file)
            let deep = (0..<80).reduce(root) { path, _ in path.appendingPathComponent("d", isDirectory: true) }
            try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
            _ = try writeFile(in: deep)
            #expect(Reclaim.estimate(root, limit: 200) == .init(allocated: allocated, comesBackNow: allocated, complete: false))
        }
    }

    @Test func aFileReplacedDuringPrivateSizeReadIsRejected() throws {
        try withDirectory { root in
            let file = try writeFile(in: root)
            let replacement = root.appendingPathComponent("replacement")
            try Data(repeating: 11, count: 2_097_152).write(to: replacement)
            let result = Reclaim.estimate(file, limit: 1) { parent, name in
                #expect(renameat(parent, "replacement", parent, name) == 0)
                return 2_097_152
            }
            #expect(result == nil)
        }
    }

    @Test func aNewHardLinkDuringPrivateSizeReadLeavesTheEstimateIncomplete() throws {
        try withDirectory { root in
            let nested = root.appendingPathComponent("nested", isDirectory: true)
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
            _ = try writeFile(in: nested)
            let result = Reclaim.estimate(root, limit: 10) { parent, name in
                guard strcmp(name, "file") == 0 else { return 0 }
                #expect(linkat(parent, name, parent, "other", 0) == 0)
                return 1_048_576
            }
            #expect(result?.complete == false)
        }
    }

    @Test func onlyLargeMajorityLossesHoldBack() {
        func estimate(_ allocated: Int64, _ comesBack: Int64) -> ReclaimEstimate {
            .init(allocated: allocated, comesBackNow: comesBack, complete: true)
        }
        #expect(estimate(100_000_000, 0).holdsBack)
        #expect(!estimate(99_999_999, 0).holdsBack)
        #expect(estimate(200_000_000, 99_999_999).holdsBack)
        #expect(!estimate(200_000_000, 100_000_000).holdsBack)
    }

    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let root = URL(fileURLWithPath: "/private/tmp/Room-Reclaim-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    private func writeFile(in root: URL) throws -> URL {
        let file = root.appendingPathComponent("file")
        try Data(repeating: 42, count: 1_048_576).write(to: file)
        return file
    }

    private func allocatedBytes(_ url: URL) throws -> Int64 {
        var info = stat()
        try #require(lstat(url.path, &info) == 0)
        return Int64(info.st_blocks) * 512
    }
}
