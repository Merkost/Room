#if !ROOM_APP_STORE
import Foundation
import Testing
@testable import RoomApp

@Suite struct RoomFullDiskAccessTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("RoomFDA-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aFileThatOpensMeansAccessIsGranted() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let open = root.appendingPathComponent("open")
        try Data("x".utf8).write(to: open)
        #expect(RoomFullDiskAccess.status(probes: [root.appendingPathComponent("missing"), open]) == .granted)
    }

    @Test func aRefusedFileMeansNotGrantedAndNoFileAtAllIsUnknown() throws {
        let root = try folder()
        let locked = root.appendingPathComponent("locked")
        try Data("x".utf8).write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: root)
        }
        #expect(RoomFullDiskAccess.status(probes: [locked]) == .notGranted)
        #expect(RoomFullDiskAccess.status(probes: [root.appendingPathComponent("missing")]) == .unknown)
        #expect(RoomFullDiskAccess.status(probes: []) == .unknown)
    }

    @Test func theProbesStayInsideTheHomeFolder() {
        let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        let probes = RoomFullDiskAccess.probes(home: home)
        #expect(!probes.isEmpty)
        #expect(probes.allSatisfy { $0.path.hasPrefix("/Users/someone/Library/") })
    }

    @MainActor @Test func aTripToSystemSettingsEndsInAReopenUntilAccessIsOn() {
        var status = RoomFullDiskAccess.Status.notGranted
        var opened: [URL] = []
        let access = RoomFullDiskAccess(read: { status }, open: { opened.append($0) })
        #expect(access.step == .off)
        access.openSettings()
        #expect(opened.count == 1 && access.step == .reopen)
        status = .granted
        access.refresh()
        #expect(access.step == .on)
        status = .notGranted
        access.refresh()
        #expect(access.step == .off, "switched off again later")
    }
}
#endif
