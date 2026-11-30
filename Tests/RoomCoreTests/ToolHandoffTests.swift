import Foundation
import Testing
@testable import RoomCore

struct ToolHandoffTests {
    private let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)

    @Test func everyHandoffSaysWhatItRemovesAndWhatIsLost() {
        #expect(Set(ToolHandoff.all.map(\.id)).count == ToolHandoff.all.count)
        for tool in ToolHandoff.all {
            #expect(!tool.command.isEmpty && !tool.removes.isEmpty && !tool.loses.isEmpty, "\(tool.id)")
            #expect(tool.docs.map { $0.scheme == "https" } ?? true, "\(tool.id)")
        }
    }

    /// A preview is run without thinking, so it must only look.
    @Test func previewsOnlyLook() {
        for preview in ToolHandoff.all.compactMap(\.preview) {
            #expect(["--dry-run", " list ", " ls", " df", " path"].contains { preview.contains($0) }, "\(preview)")
        }
    }

    /// Room's own promise is Trash only; a command that forces or skips the tool's question is never suggested.
    @Test func noCommandSkipsTheToolsOwnQuestion() {
        for command in ToolHandoff.all.map(\.command) {
            for flag in [" -f", "--force", "--yes", " -y", "--volumes", " -a ", "rm -rf"] {
                #expect(!(command + " ").contains(flag + " "), "\(command)")
            }
        }
    }

    @Test func aStoreIsListedOnlyWhereItExists() throws {
        let uv = try #require(ToolHandoff.all.first { $0.id == "uv" })
        #expect(uv.location(home: home) { _ in false } == nil)
        #expect(uv.location(home: home) { $0 == "/Users/someone/.cache/uv" }?.path == "/Users/someone/.cache/uv")
        let brew = try #require(ToolHandoff.all.first { $0.id == "homebrew" })
        #expect(brew.location(home: home) { $0 == "/usr/local/Cellar" }?.path == "/usr/local/Cellar")
        let docker = try #require(ToolHandoff.all.first { $0.id == "docker" })
        #expect(docker.location(home: home) { $0 == "/Users/someone/.docker" } != nil)
        #expect(!docker.isMeasurable, "its store sits in another app's container")
    }
}
