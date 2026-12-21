import Foundation
import Testing
@testable import RoomCore

/// The Disk Map moves whatever macOS lets a person move from home. Risky items carry a caution that must be accepted.
struct FolderTrashCautionTests {
    private let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
    private var records: URL { home.appendingPathComponent("Library/Application Support/Room", isDirectory: true) }

    private func locked(_ path: String) -> FolderProtection? {
        FolderTrashEngine.mapProtection(for: URL(fileURLWithPath: path), home: home, records: records)
    }

    private func cautions(_ path: String) -> Set<FolderCaution> {
        FolderTrashEngine.pathCautions(for: URL(fileURLWithPath: path), home: home)
    }

    @Test(arguments: ["Library/Caches/com.example.app", "Library/Application Support/Foo", "Library/Logs",
                      ".gradle", ".npm/_cacheache", "Developer/old/.build", ".zsh_history", "Applications",
                      "Applications/Tool.app", "Pictures/Photos Library.photoslibrary", "Dropbox", "Downloads/setup.dmg"])
    func whatFinderLetsYouMoveIsNotLocked(_ path: String) {
        #expect(locked("/Users/someone/\(path)") == nil)
    }

    @Test func onlyWhatMacOSKeepsHomeTrashAndRoomsRecordsAreLocked() {
        #expect(locked("/Users/someone") == .home)
        #expect(locked("/Applications/Xcode.app") == .outsideHome)
        for name in ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public", "Library", "library"] {
            #expect(locked("/Users/someone/\(name)") == .standardFolder, "macOS keeps \(name)")
        }
        #expect(locked("/Users/someone/.Trash") == .inTrash)
        #expect(locked("/Users/someone/.Trash/old") == .inTrash)
        #expect(locked("/Users/someone/Library/Application Support/Room") == .roomRecords)
        #expect(locked("/Users/someone/Library/Application Support/Room/FolderReceipts") == .roomRecords)
        #expect(locked("/Users/someone/Library/Application Support") == .roomRecords, "it holds Room's records")
    }

    @Test func riskyPlacesCarryACaution() {
        #expect(cautions("/Users/someone/Developer/old-project").isEmpty)
        #expect(cautions("/Users/someone/Downloads/setup.dmg").isEmpty)
        #expect(cautions("/Users/someone/Library/Caches/com.example.app") == [.library])
        #expect(cautions("/Users/someone/.gradle") == [.hidden])
        #expect(cautions("/Users/someone/.ssh/id_ed25519") == [.hidden, .secrets])
        #expect(cautions("/Users/someone/Library/Keychains") == [.library, .secrets])
        #expect(cautions("/Users/someone/Applications/Tool.app/Contents") == [.package])
        #expect(cautions("/Users/someone/Dropbox/old") == [.synced])
        #expect(cautions("/Users/someone/OneDrive - Work") == [.synced])
        #expect(cautions("/Users/someone/Library/Mobile Documents/com~apple~CloudDocs/a") == [.library, .synced])
        #expect(cautions("/Users/someone/megaproject").isEmpty, "a name that only starts like a cloud folder is not one")
    }

    @Test func insideALibraryPackageOfAnyKindIsACaution() {
        #expect(cautions("/Users/someone/Movies/X.fcpbundle/Event/clip.mov") == [.holdsLibrary])
        #expect(cautions("/Users/someone/Music/Song.logicx/Media/take.wav") == [.holdsLibrary])
        #expect(cautions("/Users/someone/Applications/zoom.us.app/Contents") == [.package], "two dots, still an app")
        #expect(cautions("/Users/someone/Documents/passwords.kdbx") == [.secrets])
    }

    @Test func keysFoundInsideAFolderAreACaution() async throws {
        let box = try box()
        defer { try? FileManager.default.removeItem(at: box.root) }
        _ = try file("old-mac/.ssh/id_ed25519", in: box)
        _ = try file("vault/team.kdbx", in: box)
        let engine = box.engine()
        #expect(await engine.cautions(for: box.home.appendingPathComponent("old-mac", isDirectory: true)) == [.secrets])
        #expect(await engine.cautions(for: box.home.appendingPathComponent("vault", isDirectory: true)) == [.secrets])
    }

    @Test func savedLoginsGetTheSameWarningAtTheTopLevelOrInsideAFolder() async throws {
        let box = try box()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let folder = box.home.appendingPathComponent("Tool backup", isDirectory: true)
        let engine = box.engine()
        for name in ["credentials.tfrc.json", "application_default_credentials.json", "MSAL_TOKEN_CACHE.JSON",
                     "credentials.json", ".npmrc", ".pypirc", ".git-credentials", ".env.local", "upload.p8"] {
            let item = try file("Tool backup/" + name, in: box)
            #expect(await engine.cautions(for: item).contains(.secrets), "\(name)")
            #expect(await engine.cautions(for: folder).contains(.secrets), "\(name)")
            try FileManager.default.removeItem(at: item)
        }
        _ = try file("Tool backup/credentials.tfrc.json.txt", in: box)
        _ = try file("Tool backup/my-keyboard.png", in: box)
        #expect(await engine.cautions(for: folder).isEmpty)
    }

    @Test func aDownloadedPackageFileIsNotAPieceOfAnApp() async throws {
        let box = try box()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let installer = try file("Downloads/Setup.pkg", in: box)
        _ = try file("Applications/Tool.app/Contents/part.bin", in: box)
        let engine = box.engine()
        #expect(await engine.cautions(for: installer).isEmpty)
        #expect(await engine.cautions(for: box.home.appendingPathComponent("Applications/Tool.app/Contents/part.bin")) == [.package])
        #expect(await engine.cautions(for: box.home.appendingPathComponent("Applications/Tool.app")) == [.package])
        #expect(try await engine.move([try request(installer)]).items.first?.status == .trashed)
    }

    // MARK: Moving

    private struct Box {
        let home: URL, trash: URL, receipts: URL, root: URL
        func engine() -> FolderTrashEngine {
            let trash = trash
            return FolderTrashEngine(home: home, directory: receipts) { source in
                let destination = trash.appendingPathComponent(source.lastPathComponent + "-" + UUID().uuidString)
                try FileManager.default.moveItem(at: source, to: destination)
                return destination
            }
        }
    }

    private func box() throws -> Box {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("FolderCaution-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let box = Box(home: root.appendingPathComponent("home", isDirectory: true), trash: root.appendingPathComponent("trash", isDirectory: true),
                      receipts: root.appendingPathComponent("receipts", isDirectory: true), root: root)
        for url in [box.home, box.trash, box.receipts] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        return box
    }

    private func file(_ path: String, in box: Box) throws -> URL {
        let url = box.home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 64).write(to: url)
        return url
    }

    private func request(_ url: URL, accepting: Set<FolderCaution> = []) throws -> FolderTrashRequest {
        let id = try #require(FolderTrashEngine.identity(of: url))
        return FolderTrashRequest(url: url, bytes: 64, device: id.device, inode: id.inode, accepted: accepting)
    }

    @Test func manualMovesWarnForSavedWorkAndForItemsInsideABackup() async throws {
        #expect(cautions("/Users/someone/Documents/Tasks.ofocus-backup/records.db") == [.savedWork])
        #expect(cautions("/Users/someone/Documents/Old.vault/keys.opvault/records") == [.secrets])
        #expect(cautions("/Users/someone/Documents/notes.bak.png").isEmpty)
        let box = try box()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let engine = box.engine()
        let folder = box.home.appendingPathComponent("Downloads/Old", isDirectory: true)
        _ = try file("Downloads/Old/image.png", in: box)
        let candidate = try request(folder)
        #expect(await engine.cautions(for: folder).isEmpty)
        let backup = try file("Downloads/Old/Database/notes.SQL.zst", in: box)
        #expect(await engine.cautions(for: folder) == [.savedWork])
        let stopped = try await engine.move([candidate])
        #expect(stopped.items.first?.status == .failed)
        #expect(FileManager.default.fileExists(atPath: backup.path))

        // Explicit acceptance is specific to this warning. It never authorizes new secrets.
        let approved = try request(folder, accepting: [.savedWork])
        let secret = try file("Downloads/Old/Database/.netrc", in: box)
        let newWarning = try await engine.move([approved])
        #expect(newWarning.items.first?.status == .failed)
        try FileManager.default.removeItem(at: secret)
        let moved = try await engine.move([try request(folder, accepting: [.savedWork])])
        #expect(moved.items.first?.status == .trashed)
        let restored = try #require(await engine.restore(receiptID: moved.id))
        #expect(restored.items.first?.status == .restored)
        #expect(FileManager.default.fileExists(atPath: backup.path))
    }

    @Test func aSingleFileMovesAndComesBack() async throws {
        let box = try box()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let installer = try file("Downloads/setup.dmg", in: box)
        let engine = box.engine()
        let receipt = try await engine.move([try request(installer)])
        #expect(receipt.items.first?.status == .trashed)
        #expect(!FileManager.default.fileExists(atPath: installer.path))
        let restored = try #require(await engine.restore(receiptID: receipt.id))
        #expect(restored.items.first?.status == .restored)
        #expect(FileManager.default.fileExists(atPath: installer.path))
    }

    @Test func aRiskyItemStaysUntilItsCautionIsAccepted() async throws {
        let box = try box()
        defer { try? FileManager.default.removeItem(at: box.root) }
        _ = try file("Library/Caches/com.example.app/blob", in: box)
        let cache = box.home.appendingPathComponent("Library/Caches/com.example.app", isDirectory: true)
        let engine = box.engine()

        let refused = try await engine.move([try request(cache)])
        #expect(refused.items.first?.status == .failed)
        #expect(FileManager.default.fileExists(atPath: cache.path), "nothing moved without the caution accepted")

        let moved = try await engine.move([try request(cache, accepting: [.library])])
        #expect(moved.items.first?.status == .trashed)
    }

    @Test func aLibraryFoundInsideIsACaution() async throws {
        let box = try box()
        defer { try? FileManager.default.removeItem(at: box.root) }
        _ = try file("Archive/2019/Photos Library.photoslibrary/database/db", in: box)
        let archive = box.home.appendingPathComponent("Archive", isDirectory: true)
        let engine = box.engine()
        #expect(await engine.cautions(for: archive) == [.holdsLibrary])
        #expect(try await engine.move([try request(archive)]).items.first?.status == .failed)
        #expect(try await engine.move([try request(archive, accepting: [.holdsLibrary])]).items.first?.status == .trashed)
    }

    @Test func aFolderRoomCannotReadThroughIsACaution() async throws {
        let box = try box()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                   ofItemAtPath: box.home.appendingPathComponent("Work/closed").path)
            try? FileManager.default.removeItem(at: box.root)
        }
        _ = try file("Work/closed/note", in: box)
        try FileManager.default.setAttributes([.posixPermissions: 0o000],
                                              ofItemAtPath: box.home.appendingPathComponent("Work/closed").path)
        #expect(await box.engine().cautions(for: box.home.appendingPathComponent("Work", isDirectory: true)) == [.unread])
    }

    @Test func lockedPlacesNeverMoveWhateverWasAccepted() async throws {
        let box = try box()
        defer { try? FileManager.default.removeItem(at: box.root) }
        _ = try file("Library/Caches/x", in: box)
        let library = box.home.appendingPathComponent("Library", isDirectory: true)
        let receipt = try await box.engine().move([try request(library, accepting: Set(FolderCaution.allCases))])
        #expect(receipt.items.first?.status == .failed)
        #expect(FileManager.default.fileExists(atPath: library.path))
    }

    @Test func linksStayPut() async throws {
        let box = try box()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let target = try file("Real/thing", in: box)
        let link = box.home.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(FolderTrashEngine.identity(of: link) == nil)
    }
}
