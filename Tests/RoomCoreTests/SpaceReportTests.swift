import Foundation
import Testing
@testable import RoomCore

/// Where the used space is, from what macOS says about its volumes and what Room measured. What can't be explained is
/// always shown, and nothing is stretched to make the parts add up.
struct SpaceReportTests {
    private let gb: Int64 = 1_000_000_000

    private func node(_ name: String, _ gigabytes: Int64, _ children: [RoomTreeNode] = [], partial: Bool = false) -> RoomTreeNode {
        RoomTreeNode(name: name, relativePath: name, allocatedBytes: gigabytes * gb, fileCount: 1, kindBytes: [:],
                     isPartial: partial, isDirectory: true, children: children, other: nil)
    }

    private var home: RoomTreeNode {
        node("home", 100, [
            node("Documents", 10), node("Downloads", 8), node("Pictures", 12), node("Projects", 6), node(".gradle", 9),
            node(".cache", 2), node(".Trash", 3),
            node("Library", 50, [node("Developer", 20), node("Caches", 7), node("Application Support", 9),
                                 node("Containers", 5), node("Group Containers", 1), node("Mail", 2),
                                 node("Mobile Documents", 3)]),
        ])
    }

    private var volumes: VolumeSpace { VolumeSpace(system: 14 * gb, preboot: 11 * gb, recovery: 2 * gb, vm: 3 * gb, data: 150 * gb) }

    private func report(home: RoomTreeNode? = nil, volumes: VolumeSpace? = nil, places: [SpacePlace] = []) -> SpaceReport {
        SpaceReport.make(capacity: 500 * gb, free: 320 * gb, importantFree: 345 * gb, volumes: volumes, home: home,
                         places: places)
    }

    private func bytes(_ report: SpaceReport, _ id: String) -> Int64? { report.parts.first { $0.id == id }?.bytes }

    @Test func theHomeFolderIsGroupedByWhatPeopleCallIt() {
        let report = report(home: home, volumes: volumes)
        #expect(bytes(report, "documents") == 10 * gb)
        #expect(bytes(report, "downloads") == 8 * gb)
        #expect(bytes(report, "media") == 12 * gb)
        #expect(bytes(report, "developer") == 20 * gb)
        #expect(bytes(report, "caches") == 9 * gb, "Library/Caches and .cache together")
        #expect(bytes(report, "appData") == 9 * gb)
        #expect(bytes(report, "sandboxed") == 6 * gb)
        #expect(bytes(report, "mail") == 2 * gb)
        #expect(bytes(report, "cloud") == 3 * gb)
        #expect(bytes(report, "hidden") == 9 * gb)
        #expect(bytes(report, "trash") == 3 * gb)
        #expect(bytes(report, "otherLibrary") == 3 * gb, "50 in Library, 47 of it named")
        #expect(bytes(report, "otherHome") == 6 * gb, "Projects")
        #expect(report.parts.filter { $0.isHome }.reduce(0) { $0 + $1.bytes } == 100 * gb, "nothing counted twice")
    }

    /// A folder big enough to matter is named, so the largest row is never an unnamed pile.
    @Test func aLargeFolderOfThePersonsOwnIsNamed() {
        let report = report(home: node("home", 100, [node("StudioProjects", 70), node("small", 2), node("Movies", 1)]))
        #expect(bytes(report, "folder:StudioProjects") == 70 * gb)
        #expect(report.parts.first { $0.id == "folder:StudioProjects" }?.title == "StudioProjects")
        #expect(bytes(report, "folder:small") == nil)
        #expect(bytes(report, "otherHome") == 29 * gb)
        #expect(report.parts.filter(\.isHome).reduce(0) { $0 + $1.bytes } == 100 * gb)
    }

    @Test func whatOnlyItsOwnAppShouldClearIsNamedApart() {
        let report = report(home: node("home", 40, [node("Library", 40, [
            node("Application Support", 30, [node("MobileSync", 22)]), node("Messages", 6), node("Mail", 4)])]))
        #expect(bytes(report, "backups") == 22 * gb)
        #expect(bytes(report, "appData") == 8 * gb, "the backups are not counted twice")
        #expect(bytes(report, "messages") == 6 * gb && bytes(report, "mail") == 4 * gb)
        #expect(report.parts.filter(\.isHome).reduce(0) { $0 + $1.bytes } == 40 * gb)
        #expect(report.parts.first { $0.id == "backups" }?.note.contains("can’t be recovered") == true)
    }

    @Test func macOSAndSwapComeFromTheVolumes() {
        let report = report(home: home, volumes: volumes)
        #expect(bytes(report, "system") == 27 * gb)
        #expect(bytes(report, "swap") == 3 * gb)
    }

    @Test func whatIsLeftOverIsSaidAsUnexplained() {
        let report = report(home: home, volumes: volumes, places: [SpacePlace(id: "homebrew", title: "Homebrew", note: "", bytes: 5 * gb)])
        #expect(bytes(report, "homebrew") == 5 * gb)
        #expect(bytes(report, SpaceReport.unexplainedID) == 45 * gb, "180 used − 100 home − 30 macOS − 5 Homebrew")
        #expect(report.parts.reduce(0) { $0 + $1.bytes } == report.used)
        #expect(!report.overlapped)
    }

    @Test func partsThatAddUpToMoreThanIsUsedAreSaidToOverlap() {
        let report = report(home: node("home", 400, [node("Documents", 400)]), volumes: volumes)
        #expect(report.overlapped, "shared and cloned files are counted once per copy")
        #expect(bytes(report, SpaceReport.unexplainedID) == nil, "never a negative remainder")
        #expect(bytes(report, "documents") == 400 * gb, "and nothing is shrunk to fit")
    }

    @Test func withoutAMapOrVolumesTheUsedSpaceIsStillShown() {
        let report = report()
        #expect(report.parts.map(\.id) == [SpaceReport.unexplainedID])
        #expect(bytes(report, SpaceReport.unexplainedID) == 180 * gb)
    }

    @Test func purgeableSpaceIsKeptApartFromTheParts() {
        #expect(report().purgeable == 25 * gb)
        let none = SpaceReport.make(capacity: 500 * gb, free: 320 * gb, importantFree: 100 * gb, volumes: nil, home: nil,
                                    places: [])
        #expect(none.purgeable == 0)
    }

    @Test func theSystemDataShareIsTheSumOfWhatMacOSUsuallyCountsThere() {
        let report = report(home: home, volumes: volumes)
        // caches 9, app data 9, sandboxed 6, hidden 9, other Library 3, developer 20, swap 3. The 50 Room can't
        // explain may well be someone's photo library, which the scan leaves out.
        #expect(report.systemDataBytes == 59 * gb)
    }

    @Test func largestFirstWithTheUnexplainedLast() {
        let parts = report(home: home, volumes: volumes).parts
        #expect(parts.last?.id == SpaceReport.unexplainedID)
        #expect(parts.dropLast().map(\.bytes) == parts.dropLast().map(\.bytes).sorted(by: >))
    }

    @Test func aPartlyReadFolderSaysAtLeast() {
        let report = report(home: node("home", 10, [node("Documents", 10, partial: true)]))
        #expect(report.parts.first { $0.id == "documents" }?.atLeast == true)
    }

    @Test func volumesAreReadFromDiskutilForOneContainer() throws {
        func volume(_ role: [String], _ used: Int64) -> [String: Any] { ["Roles": role, "CapacityInUse": used] }
        let plist: [String: Any] = ["Containers": [
            ["ContainerReference": "disk1", "Volumes": [volume(["Recovery"], 1)]],
            ["ContainerReference": "disk3", "Volumes": [volume(["System"], 14), volume(["Preboot"], 11),
                volume(["Recovery"], 2), volume(["VM"], 3), volume(["Data"], 150), volume([], 7)]],
        ]]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        #expect(VolumeSpace.parse(data, container: "disk3") == VolumeSpace(system: 14, preboot: 11, recovery: 2, vm: 3, data: 150))
        #expect(VolumeSpace.parse(data, container: "disk9") == nil)
        #expect(VolumeSpace.parse(Data("nope".utf8), container: "disk3") == nil)
    }

    @Test func theLargestFoldersOfAPlaceAreNamedUpToThree() {
        let format: (Int64) -> String = { "\($0 / 1_000_000) MB" }
        let sizes: [(name: String, bytes: Int64)] = [("small", 99_000_000), ("agent", 6_000_000_000), ("tests", 905_000_000),
                                                     ("node", 326_000_000), ("pages", 200_000_000)]
        #expect(SpacePlace.largestLine(sizes, format: format) == "Largest: agent 6000 MB · tests 905 MB · node 326 MB")
        #expect(SpacePlace.largestLine([("small", 99_000_000)], format: format) == nil)
        let place = SpacePlace(id: "sharedTemporary", title: "Shared temporary folder", note: "", bytes: 7 * gb,
                               largest: "Largest: agent 6 GB")
        let part = report(home: nil, volumes: nil, places: [place]).parts.first { $0.id == "sharedTemporary" }
        #expect(part?.largest == "Largest: agent 6 GB")
    }
}
