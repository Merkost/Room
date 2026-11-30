import Foundation
import Testing
@testable import RoomCore

/// The large folders Developer can describe: found by name and size only, never a build folder, a linked folder or
/// somewhere keys live.
@Suite("Other large folders in Developer", .serialized)
struct DeveloperOtherFoldersTests {
    @Test func itFindsTheThreeKindsAndNothingElse() async throws {
        let home = try Home()
        defer { home.remove() }
        let result = await home.find()

        #expect(home.paths(result, .projectFolder) == ["code/site/docs", "code/site/fixtures"],
                "not its build folder, its repository or the folder holding another project")
        #expect(home.paths(result, .homeData) == [".mystery"], "keys, explained folders and links are left out")
        #expect(home.paths(result, .unknownProject) == ["code/zig-play", "src/lua-tool"],
                "the Documents folder itself is never called a project")
        #expect(!result.partial)
        #expect(result.folders.map(\.bytes) == result.folders.map(\.bytes).sorted(by: >))
        let fixtures = try #require(result.folders.first { $0.url.lastPathComponent == "fixtures" })
        #expect(fixtures.files == 2 && fixtures.bytes >= 400_000 && fixtures.modifiedAt != nil)
        #expect(fixtures.project?.lastPathComponent == "site" && !fixtures.tools.isEmpty)
        #expect(result.folders.first { $0.place == .unknownProject }?.tools == ["Zig"])
    }

    @Test func skippedFoldersSmallOnesAndLimitsAreRespected() async throws {
        let home = try Home()
        defer { home.remove() }
        let skipped = await home.find(excluding: [home.url("code").path])
        #expect(skipped.folders.map { $0.url.lastPathComponent }.sorted() == [".mystery", "lua-tool"])

        var large = DeveloperOtherFolders.Limits()
        large.smallest = 350_000
        let filtered = await home.find(limits: large)
        #expect(filtered.folders.map { $0.url.lastPathComponent } == ["fixtures"])

        var one = DeveloperOtherFolders.Limits()
        one.smallest = 1
        one.most = 1
        let capped = await home.find(limits: one)
        #expect(capped.folders.map { $0.url.lastPathComponent } == ["fixtures"] && capped.partial)

        var shallow = DeveloperOtherFolders.Limits()
        shallow.smallest = 1
        shallow.maximumDirectories = 1
        let cut = await home.find(limits: shallow)
        #expect(cut.partial && cut.folders.allSatisfy { $0.place != .unknownProject })
    }

    @Test func theStandardLimitsListOnlyLargeFolders() async throws {
        let home = try Home()
        defer { home.remove() }
        let result = await home.find(limits: DeveloperOtherFolders.Limits())
        #expect(result.folders.isEmpty, "nothing here reaches the smallest size Room describes")
        #expect(DeveloperOtherFolders.Limits().smallest == FolderEvidence.smallestSubject)
    }

    @Test(arguments: [
        (["build"], ["main.zig", "other.zig"], "Zig"),
        (["zig-out"], ["main.zig"], nil as String?),
        (["sources"], ["main.zig", "other.zig"], nil),
        (["dist"], ["notes.txt", "more.txt"], nil),
        (["dist"], ["A.hs", "B.hs", "c.lua"], "Haskell"),
    ])
    func aProjectOfAnUnknownKindNeedsSourcesBesideABuild(folders: [String], files: [String], expected: String?) throws {
        let home = try Home()
        defer { home.remove() }
        let folder = home.url("probe")
        for name in folders { try home.make("probe/" + name) }
        for name in files { try home.write("probe/" + name, bytes: 1) }
        #expect(DeveloperOtherFolders.language(of: folder, names: folders + files) == expected)
    }

    @Test func theCataloguesNameTheirOwnHiddenFolders() {
        let configuration = CacheConfiguration(roots: [
            CacheRoot(id: "one", title: "One", subtitle: "", symbol: "folder", category: "developer",
                      url: URL(fileURLWithPath: "/Users/someone/.tool/cache", isDirectory: true), consequence: ""),
            CacheRoot(id: "two", title: "Two", subtitle: "", symbol: "folder", category: "developer",
                      url: URL(fileURLWithPath: "/private/var/elsewhere", isDirectory: true), consequence: ""),
        ], homeDirectory: URL(fileURLWithPath: "/Users/someone", isDirectory: true))
        #expect(DeveloperOtherFolders.catalogued(configuration) == [".tool"])
    }

    private struct Home {
        let home = URL(fileURLWithPath: "/private/tmp/RoomOtherFolders-" + UUID().uuidString, isDirectory: true)

        init() throws {
            try write("code/site/package.json", bytes: 2)
            try write("code/site/node_modules/library/index.js", bytes: 500_000)
            try write("code/site/.git/objects", bytes: 500_000)
            try write("code/site/fixtures/one.bin", bytes: 300_000)
            try write("code/site/fixtures/nested/two.bin", bytes: 100_000)
            try write("code/site/docs/page.html", bytes: 100_000)
            try write("code/site/packages/inner/package.json", bytes: 2)
            try write(".mystery/data", bytes: 200_000)
            try write(".ssh/known_hosts", bytes: 200_000)
            try write(".explained/data", bytes: 200_000)
            try write("src/lua-tool/main.lua", bytes: 100_000)
            try write("src/lua-tool/other.lua", bytes: 100)
            try write("src/lua-tool/out/bundle", bytes: 100_000)
            try write("code/zig-play/src/main.zig", bytes: 100_000)
            try write("code/zig-play/src/other.zig", bytes: 100)
            try write("code/zig-play/zig-out/program", bytes: 100_000)
            try write("Documents/src/main.zig", bytes: 100_000)
            try write("Documents/src/other.zig", bytes: 100)
            try write("Documents/zig-out/program", bytes: 100_000)
            try FileManager.default.createSymbolicLink(at: url(".linked"), withDestinationURL: url(".mystery"))
            try FileManager.default.createSymbolicLink(at: url("code/linked"), withDestinationURL: url("code/zig-play"))
        }

        func url(_ path: String) -> URL { home.appendingPathComponent(path, isDirectory: true).roomLexicallyNormalized }

        func make(_ path: String) throws {
            try FileManager.default.createDirectory(at: url(path), withIntermediateDirectories: true)
        }

        func write(_ path: String, bytes: Int) throws {
            let file = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: bytes).write(to: file)
        }

        func find(excluding: Set<String> = [], limits: DeveloperOtherFolders.Limits? = nil) async -> DeveloperOtherFolders.Result {
            let scan = await DeveloperProjectScanner.scan(home: home, progress: { _ in })
            var small = DeveloperOtherFolders.Limits()
            small.smallest = 1
            return await DeveloperOtherFolders.find(home: home, projects: scan.projects, known: [".explained"],
                                                    excluding: excluding, limits: limits ?? small)
        }

        func paths(_ result: DeveloperOtherFolders.Result, _ place: FolderPlace) -> [String] {
            result.folders.filter { $0.place == place }.map { String($0.url.path.dropFirst(home.path.count + 1)) }.sorted()
        }

        func remove() { try? FileManager.default.removeItem(at: home) }
    }
}
