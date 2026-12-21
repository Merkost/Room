import Foundation
import Testing
@testable import RoomApp

struct RoomCleanupReviewTests {
    @Test func oneVerifiedDownloadUsesTheSameBucketAsFind() {
        let url = URL(fileURLWithPath: "/sample/.npm/_cacache/content-v2/sha512/0a/1f/a-long-object-name")
        let entry = RoomCleanupCandidate(id: UUID(), name: "npm download", url: url, bytes: 10,
                                         identity: nil, fingerprint: nil, scannedDevice: nil)
        let name = RoomReviewNames.partial("Verified npm downloads", entry: entry, verifiedNPM: true)
        #expect(name == "Verified npm downloads · 0a/1f")
        #expect(RoomReviewNames.spoken(name, parent: url.deletingLastPathComponent(), hidden: true) == "Place, name hidden")
    }

    @Test func hiddenReviewDetailsOmitPathsAndUseAGenericError() {
        let folder = URL(fileURLWithPath: "/sample/Private Project")
        let error = "Could not read \(folder.path)"
        let hidden = RoomReviewPrivacy.Permission(folder, inTrash: true, hidden: true)
        let visible = RoomReviewPrivacy.Permission(folder, inTrash: true, hidden: false)
        #expect(hidden.path == nil)
        #expect(hidden.allowLabel == "Allow this folder")
        #expect(visible.path == "Item in Trash · /sample/Private Project")
        #expect(visible.allowLabel == "Allow exactly /sample/Private Project")
        #expect(RoomReviewPrivacy.error(error, hidden: true) == "Room couldn’t complete that.")
        #expect(RoomReviewPrivacy.error(error, hidden: false) == error)
        #expect(RoomReviewPrivacy.error(nil, hidden: true) == nil)
    }

    @Test func indexedMapLookupMatchesSelectionBoundaries() {
        let entries = ["/cache-backup/a", "/cache/子/a", "/cache/file", "/cache/child-sibling/a", "/cache/child/z",
                       "/unicode/\u{0301}early", "/unicode/子", "/accent-only/\u{0301}early", "/café/entry"]
            .map { URL(fileURLWithPath: $0) }
        let index = RoomMapCleanupPathIndex(entries.map(\.path))
        let probes = ["/", "/cache", "/cache/子", "/cache/file", "/cache/child", "/cache/child-sib",
                      "/cache/other", "/cache-b", "/missing", "/unicode", "/accent-only", "/cafe\u{0301}"]
        for path in probes {
            for includesContents in [false, true] {
                let expected = entries.contains { RoomMapCleanup.matches($0, path: path, includesContents: includesContents) }
                #expect(index.contains(path: path, includesContents: includesContents) == expected)
            }
        }
        #expect(!RoomMapCleanupPathIndex([]).contains(path: "/", includesContents: true))
    }

    @Test func repeatedSiblingsAndDeepBranchesKeepAllAncestors() {
        var paths: [String] = []
        for prefix in ["/data/Build", "/data/Builder", "/data/Build/nested", "/sibling/Build", "/deep/one/two/three"] {
            paths += (0..<200).map { prefix + "/result-\($0)" }
        }
        for order in [paths, Array(paths.reversed())] {
            let index = RoomMapCleanupPathIndex(order)
            for parent in ["/", "/data", "/data/Build", "/data/Build/nested", "/sibling", "/deep", "/deep/one/two"] {
                #expect(index.contains(path: parent, includesContents: true))
                #expect(!index.contains(path: parent, includesContents: false))
            }
            for sibling in ["/dat", "/Data", "/data/Buil", "/sibling/Builder", "/deep/one/two/four"] {
                #expect(!index.contains(path: sibling, includesContents: true))
            }
            #expect(index.contains(path: "/data/Build/result-199", includesContents: false))
        }
    }

    @Test func commitLabelEqualsSelectedSumAtEveryToggle() {
        let a = RoomCleanupReview.Row(id: "a", name: "A", bytes: 7, consequence: "Rebuilt", entryIDs: [UUID()], parentFolders: ["/a"])
        let b = RoomCleanupReview.Row(id: "b", name: "B", bytes: 14, consequence: "Rebuilt", entryIDs: [UUID()], parentFolders: ["/b"])
        var review = RoomCleanupReview(rows: [a, b], selected: ["a", "b"], store: false)
        #expect(review.commit == .move(21))
        review.toggle("a")
        #expect(review.commit == .move(14) && review.selectedEntryIDs == b.entryIDs)
        review.toggle("b")
        #expect(review.commit == .selectAtLeastOne)
        #expect(!review.canCommit)
    }

    @Test func narrowingKeepsSharedGrants() {
        let a = RoomCleanupReview.Row(id: "a", name: "A", bytes: 7, consequence: "", entryIDs: [], parentFolders: ["/a", "/shared"])
        let b = RoomCleanupReview.Row(id: "b", name: "B", bytes: 14, consequence: "", entryIDs: [], parentFolders: ["/b", "/shared"])
        var review = RoomCleanupReview(rows: [a, b], selected: ["a", "b"], store: true, allowed: ["/a", "/shared"])
        #expect(review.commit == .allow(1))
        review.toggle("a")
        #expect(review.allowed == ["/shared"] && review.commit == .allow(1))
        review.toggle("a")
        #expect(review.allowed == ["/shared"] && review.commit == .allow(2))
    }

    @Test func rowTicksOnlyAfterAllItemsAreSaved() {
        let first = UUID(), second = UUID()
        let row = RoomCleanupReview.Row(id: "one", name: "A", bytes: 7, consequence: "", entryIDs: [first, second], parentFolders: [])
        let review = RoomCleanupReview(rows: [row], selected: ["one"], store: false)
        #expect(review.tickedRows(reported: [first]).isEmpty)
        #expect(review.tickedRows(reported: [first, second]) == ["one"])
    }

    @Test func movingDisablesCancelAndToggling() {
        let row = RoomCleanupReview.Row(id: "one", name: "A", bytes: 7, consequence: "", entryIDs: [], parentFolders: [])
        var review = RoomCleanupReview(rows: [row], selected: ["one"], store: false, phase: .moving)
        review.toggle("one")
        #expect(review.selected == ["one"] && !review.canCancel && !review.canCommit)
    }
}
