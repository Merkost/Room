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

    private func lock(_ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
    }

    private func cleanUp(_ root: URL, locked: [URL]) {
        for url in locked { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
        try? FileManager.default.removeItem(at: root)
    }

    private let places = [
        RoomFullDiskAccess.Place(name: "Mail", paths: ["Mail", "MailBox"]),
        RoomFullDiskAccess.Place(name: "Messages", paths: ["Messages"]),
        RoomFullDiskAccess.Place(name: "Notes", paths: ["Notes"]),
    ]

    @Test func everyPlaceThatIsThereOpeningMeansGranted() throws {
        let root = try folder()
        defer { cleanUp(root, locked: []) }
        for name in ["MailBox", "Messages"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        #expect(RoomFullDiskAccess.reading(home: root, places: places) == .init(status: .granted))
    }

    @Test func someClosedPlacesMeanPartialAndAreNamed() throws {
        let root = try folder()
        let mail = root.appendingPathComponent("Mail"), notes = root.appendingPathComponent("Notes")
        for url in [mail, notes, root.appendingPathComponent("Messages")] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try lock(mail); try lock(notes)
        defer { cleanUp(root, locked: [mail, notes]) }
        #expect(RoomFullDiskAccess.reading(home: root, places: places) == .init(status: .partial, locked: ["Mail", "Notes"]))
    }

    @Test func everyPlaceClosedIsNotGrantedAndNoPlaceAtAllIsUnknown() throws {
        let root = try folder()
        let messages = root.appendingPathComponent("Messages")
        try FileManager.default.createDirectory(at: messages, withIntermediateDirectories: true)
        try lock(messages)
        defer { cleanUp(root, locked: [messages]) }
        #expect(RoomFullDiskAccess.reading(home: root, places: places) == .init(status: .notGranted, locked: ["Messages"]))
        #expect(RoomFullDiskAccess.reading(home: root.appendingPathComponent("missing"), places: places) == .init(status: .unknown))
        #expect(RoomFullDiskAccess.reading(home: root, places: []) == .init(status: .unknown))
    }

    @Test func thePlacesStayInsideTheHomeLibrary() {
        let places = RoomFullDiskAccess.places
        #expect(places.count >= 4)
        #expect(places.allSatisfy { !$0.paths.isEmpty && $0.paths.allSatisfy { $0.hasPrefix("Library/") } })
    }

    @Test func theCantSeeLineNamesThePlacesOrSaysNothing() {
        #expect(RoomFullDiskAccessWords.cantSee([]) == nil)
        #expect(RoomFullDiskAccessWords.cantSee(["Mail", "Notes"]) == "Room can’t see: Mail and Notes.")
    }

    @MainActor @Test func aTripToSystemSettingsEndsInAReopenUntilAccessIsOn() {
        var status = RoomFullDiskAccess.Status.notGranted
        var opened: [URL] = []
        let access = RoomFullDiskAccess(read: { .init(status: status) }, open: { opened.append($0) })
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

    @MainActor @Test func someFoldersShowAsSomeUntilATripToSettings() {
        let access = RoomFullDiskAccess(read: { .init(status: .partial, locked: ["Mail"]) }, open: { _ in })
        #expect(access.step == .some && access.locked == ["Mail"])
        #expect(RoomFullDiskAccessWords.button(.some) == RoomFullDiskAccessWords.button(.on))
        access.openSettings()
        #expect(access.step == .reopen)
    }
}
#endif
