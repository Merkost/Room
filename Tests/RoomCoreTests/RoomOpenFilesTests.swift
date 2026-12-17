#if !ROOM_APP_STORE
import Darwin
import Foundation
import Testing
@testable import RoomCore

@Suite("Open files matching a receipt")
struct RoomOpenFilesTests {
    @Test func matchesOnlyUnlinkedReceiptFilesOnceUntilTheirLastClose() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RoomOpen-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        func file(_ name: String) throws -> (URL, FileHandle, FileIdentity) {
            let url = root.appendingPathComponent(name)
            try Data(repeating: 41, count: 257_123).write(to: url)
            let handle = try FileHandle(forReadingFrom: url)
            var info = stat()
            try #require(fstat(handle.fileDescriptor, &info) == 0)
            return (url, handle, FileIdentity(info))
        }
        let (url, handle, identity) = try file("moved")
        let other = try FileHandle(forReadingFrom: url)
        let (unrelated, unused, _) = try file("unrelated")
        defer { try? unused.close() }
        try FileManager.default.removeItem(at: unrelated)
        let pid = getpid()
        let device = identity.device
        let pids: [Int32] = [-1, pid, pid]
        #expect(await RoomOpenFiles.check(pids: pids, receipts: [identity], device: device).isEmpty)
        try FileManager.default.removeItem(at: url)
        let matches = await RoomOpenFiles.check(pids: pids, receipts: [identity, identity], device: device)
        #expect(matches.count == 1)
        let first = try #require(matches.first)
        #expect(first.holders == [pid])
        #expect(first.inode == identity.inode)
        #expect(first.logicalBytes == identity.byteCount)
        #expect(await RoomOpenFiles.check(pids: [-1], receipts: [identity], device: device).isEmpty)
        #expect(await RoomOpenFiles.check(pids: pids, receipts: [identity], device: device + 1).isEmpty)
        var updated = stat()
        try #require(fstat(handle.fileDescriptor, &updated) == 0)
        updated.st_mtimespec.tv_sec += 1
        #expect(await RoomOpenFiles.check(pids: pids, receipts: [FileIdentity(updated)], device: device).isEmpty)
        try handle.close()
        #expect(await RoomOpenFiles.check(pids: pids, receipts: [identity], device: device).count == 1)
        try other.close()
        #expect(await RoomOpenFiles.check(pids: pids, receipts: [identity], device: device).isEmpty)
    }
}
#endif
