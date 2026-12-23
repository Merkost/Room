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
        for item in found {
            let stamp = try #require(item.stamp)
            let identity = try #require(FileIdentity.scanRoot(item.url))
            #expect(stamp.matchesRoot(identity))
            #expect(stamp.device == item.scannedDevice)
        }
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

    @Test func oneRecentChildKeepsAnOtherwiseOldPackage() throws {
        let downloads = try folder()
        defer { try? FileManager.default.removeItem(at: downloads) }
        let child = try write("Suite.mpkg/Contents/Packages/one.bin", in: downloads, bytes: 11_000_000)
        let package = downloads.appendingPathComponent("Suite.mpkg", isDirectory: true)
        #expect(OldInstallerFinder.find(in: [downloads], now: later).count == 1)
        #expect(OldInstallerFinder.isStillOld(package, now: later))
        try FileManager.default.setAttributes([.modificationDate: later.addingTimeInterval(-86_400)],
                                              ofItemAtPath: child.path)
        #expect(OldInstallerFinder.find(in: [downloads], now: later).isEmpty)
        #expect(!OldInstallerFinder.isStillOld(package, now: later))
    }

    @Test func aPackageNameCannotHideCredentialsGameProgressOrBackups() throws {
        let downloads = try folder()
        defer { try? FileManager.default.removeItem(at: downloads) }
        try write("Archive.pkg/Contents/components/credentials.tfrc.json", in: downloads)
        try write("Game.pkg/Saves/first.savegame", in: downloads)
        try write("Tools.pkg/Contents/Tasks.ofocus-backup", in: downloads)
        try write("Server.pkg/Contents/data.dump.zip", in: downloads)
        let nested = try write("Personal.ofocus-backup/Archive.dmg", in: downloads)
        #expect(!OldInstallerFinder.isStillOld(nested, now: later))
        #expect(OldInstallerFinder.find(in: [downloads], now: later).isEmpty)
    }

    @Test func repeatedRootsAndHardLinksCannotInflateAnInstallerOffer() throws {
        let downloads = try folder()
        defer { try? FileManager.default.removeItem(at: downloads) }
        let file = try write("Tool.dmg", in: downloads)
        let measured = OldInstallerFinder.find(in: [downloads, downloads.roomWithoutSystemAliases], now: later)
        #expect(measured.map { RoomProtectionPath($0.url.path) } == [RoomProtectionPath(file.path)])
        let identity = try #require(FileIdentity.scanRoot(file))
        #expect(measured.first?.stamp?.matchesRoot(identity) == true)
        try FileManager.default.linkItem(at: file, to: downloads.appendingPathComponent("Same.dmg"))
        #expect(OldInstallerFinder.find(in: [downloads], now: later).isEmpty)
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

    @Test func aCancelledSearchFindsNothing() async throws {
        let downloads = try folder()
        defer { try? FileManager.default.removeItem(at: downloads) }
        try write("a.dmg", in: downloads)
        let later = later
        #expect(OldInstallerFinder.find(in: [downloads], now: later).count == 1)
        let found = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return OldInstallerFinder.find(in: [downloads], now: later)
        }.value
        #expect(found.isEmpty)
    }

    @Test func aMissingFolderIsJustEmpty() {
        #expect(OldInstallerFinder.find(in: [URL(fileURLWithPath: "/nowhere-\(UUID())")], now: Date()).isEmpty)
    }
}
