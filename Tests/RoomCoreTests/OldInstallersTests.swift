import Foundation
import Testing
@testable import RoomCore

struct OldInstallersTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Installers-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    private func write(_ path: String, in folder: URL, bytes: Int = 11_000_000, modified: Date? = nil) throws -> URL {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: url)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
        return url
    }

    /// Files written now are forty days old when asked about from here.
    private var later: Date { Date().addingTimeInterval(40 * 86_400) }

    @Test func findsLargeInstallersLeftUnchangedForAMonth() throws {
        let downloads = try folder()
        defer { try? FileManager.default.removeItem(at: downloads) }
        try write("Tool.dmg", in: downloads, bytes: 14_000_000)
        try write("Setup.PKG", in: downloads, bytes: 12_000_000)
        try write("old/Xcode.xip", in: downloads, bytes: 11_000_000)
        try write("photo.zip", in: downloads)
        try write("disc.iso", in: downloads)
        try write("tiny.dmg", in: downloads, bytes: 1_000)
        try write("deep/er/Buried.dmg", in: downloads)
        let found = OldInstallerFinder.find(in: [downloads], now: later)
        #expect(found.map(\.url.lastPathComponent) == ["Tool.dmg", "Setup.PKG", "Xcode.xip"], "largest first, installers only")
        #expect(found.allSatisfy { $0.bytes >= OldInstallerFinder.smallest })
    }

    @Test func recentOnesAndLinksAreLeft() throws {
        let downloads = try folder()
        defer { try? FileManager.default.removeItem(at: downloads) }
        try write("New.dmg", in: downloads, modified: later.addingTimeInterval(-86_400))
        let target = try write("Real.dmg", in: downloads)
        try FileManager.default.createSymbolicLink(at: downloads.appendingPathComponent("Alias.dmg"), withDestinationURL: target)
        #expect(OldInstallerFinder.find(in: [downloads], now: later).map(\.url.lastPathComponent) == ["Real.dmg"])
        #expect(OldInstallerFinder.find(in: [downloads], now: Date()).isEmpty, "nothing is old yet")
    }

    @Test func anInstallerThatIsAFolderIsMeasuredWhole() throws {
        let downloads = try folder()
        defer { try? FileManager.default.removeItem(at: downloads) }
        try write("Suite.mpkg/Contents/Packages/one.bin", in: downloads, bytes: 11_000_000)
        let found = OldInstallerFinder.find(in: [downloads], now: later)
        #expect(found.map(\.url.lastPathComponent) == ["Suite.mpkg"])
        #expect((found.first?.bytes ?? 0) >= 11_000_000)
    }

    @Test func aCrowdedSubfolderDoesNotHideTheInstallersBesideIt() throws {
        let downloads = try folder()
        defer { try? FileManager.default.removeItem(at: downloads) }
        for index in 0..<12 { try write("dataset/\(index).bin", in: downloads, bytes: 10) }
        for name in ["a.dmg", "m.dmg", "z.dmg"] { try write(name, in: downloads) }
        // Room for the four items at the top and nothing more.
        let found = OldInstallerFinder.find(in: [downloads], now: later, mostLookedAt: 4)
        #expect(Set(found.map(\.url.lastPathComponent)) == ["a.dmg", "m.dmg", "z.dmg"])
    }

    @Test func aMissingFolderIsJustEmpty() {
        #expect(OldInstallerFinder.find(in: [URL(fileURLWithPath: "/nowhere-\(UUID())")], now: Date()).isEmpty)
    }
}
