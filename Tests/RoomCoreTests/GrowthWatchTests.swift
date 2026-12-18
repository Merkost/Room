import Foundation
import Testing
@testable import RoomCore

/// When Room says the disk is filling, and what it names as the cause.
struct GrowthWatchTests {
    private let gb: Int64 = 1_000_000_000

    private func place(_ name: String, _ gigabytes: Int64, complete: Bool = true) -> SizedPlace {
        SizedPlace(id: "/home/\(name)", name: name, bytes: gigabytes * gb, complete: complete)
    }

    @Test func itSpeaksForABigDropOrForGoingUnderTheFloor() {
        #expect(GrowthWatch.reason(before: 60 * gb, now: 48 * gb, floor: 10 * gb) == .dropped(12 * gb))
        #expect(GrowthWatch.reason(before: 60 * gb, now: 55 * gb, floor: 10 * gb) == nil, "an ordinary day")
        #expect(GrowthWatch.reason(before: 12 * gb, now: 9 * gb, floor: 10 * gb) == .belowFloor)
        #expect(GrowthWatch.reason(before: 9 * gb, now: 8 * gb, floor: 10 * gb) == nil, "already under: said once")
        #expect(GrowthWatch.reason(before: 30 * gb, now: 8 * gb, floor: 10 * gb) == .belowFloor, "the worse news wins")
        #expect(GrowthWatch.reason(before: 48 * gb, now: 60 * gb, floor: 10 * gb) == nil)
    }

    @Test func theCauseIsWhatGrewMost() {
        let causes = GrowthWatch.causes(from: [place("a", 10), place("b", 4), place("c", 20)],
                                        to: [place("a", 24), place("b", 7), place("c", 12)])
        #expect(causes == [GrowthCause(name: "a", grew: 14 * gb), GrowthCause(name: "b", grew: 3 * gb)])
    }

    @Test func smallGrowthIsNotACause() {
        let before = [SizedPlace(id: "/home/a", name: "a", bytes: gb, complete: true)]
        let after = [SizedPlace(id: "/home/a", name: "a", bytes: gb + 900_000_000, complete: true)]
        #expect(GrowthWatch.causes(from: before, to: after).isEmpty)
    }

    @Test func aNewFolderGrewByAllOfIt() {
        #expect(GrowthWatch.causes(from: [place("a", 1)], to: [place("a", 1), place("new", 5)])
            == [GrowthCause(name: "new", grew: 5 * gb)])
    }

    /// A size Room only read part of is a floor. It can show growth past an earlier full size, never the other way.
    @Test func partSizesNeverInventGrowth() {
        #expect(GrowthWatch.causes(from: [place("a", 10, complete: false)], to: [place("a", 30)]).isEmpty,
                "the earlier size was only a floor")
        #expect(GrowthWatch.causes(from: [place("a", 10)], to: [place("a", 16, complete: false)])
            == [GrowthCause(name: "a", grew: 6 * gb)])
    }

    @Test func aRepeatedOrInvalidMeasurementCannotMakeAPlaceLookLarger() {
        let old = place("a", 1), later = place("a", 4)
        #expect(GrowthWatch.causes(from: [old, later], to: [later]).isEmpty)
        #expect(GrowthWatch.causes(from: [old], to: [later, later]).isEmpty)
        #expect(GrowthWatch.causes(from: [place("a", -3)], to: [old]).isEmpty)
        #expect(GrowthWatch.causes(from: [old], to: [later, place("b", 0)]) == [GrowthCause(name: "a", grew: 3 * gb)])
    }

    @Test func sensitiveSupportFoldersAreExcludedRegardlessOfCase() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("growth-private-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let support = home.appendingPathComponent("Library/Application Support")
        for child in ["COM.Apple.TCC", "MobileSYNC", "addressbook", "CloudDocs", "knowledge", "Ordinary"] {
            try FileManager.default.createDirectory(at: support.appendingPathComponent(child), withIntermediateDirectories: true)
        }
        #expect(GrowthWatch.places(home: home, owners: [:]).map(\.name) == ["Ordinary"])
    }

    @Test func atMostThreeCausesAreNamed() {
        let after = (1...6).map { place("p\($0)", Int64($0 + 1)) }
        #expect(GrowthWatch.causes(from: [], to: after).map(\.name) == [], "with nothing to compare, nothing is claimed")
        #expect(GrowthWatch.causes(from: [place("z", 1)], to: after).count == 3)
    }

    @Test func placesAreNamedAndPrivateOnesAreLeftAlone() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("growth-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        for path in ["Library/Developer/Xcode/DerivedData", "Library/Caches/com.spotify.client",
                     "Library/Application Support/AddressBook", "Library/Application Support/com.apple.TCC",
                     "Library/Application Support/Slack", ".gradle", "Documents/thesis", "Downloads/big"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let places = GrowthWatch.places(home: home, owners: ["com.spotify.client": "Spotify"])
        #expect(Set(places.map(\.name)) == ["Xcode build data", "Spotify", "Slack", "Gradle"],
                "no Documents or Downloads: reading them in the background would put a permission question on screen")
    }

    @Test func aParentThatIsALinkElsewhereIsNotEntered() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("growth-link-\(UUID())")
        let elsewhere = FileManager.default.temporaryDirectory.appendingPathComponent("growth-away-\(UUID())")
        defer { for url in [home, elsewhere] { try? FileManager.default.removeItem(at: url) } }
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Library"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: elsewhere.appendingPathComponent("thing"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".cache"), withDestinationURL: elsewhere)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("Library/Caches"), withDestinationURL: elsewhere)
        #expect(GrowthWatch.places(home: home, owners: [:]).isEmpty)
    }

    @Test func growthUsesTheOwnerOfAnUpdaterAndKeepsSiblingNamesDistinct() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("room-growth-owners-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let parent = home.appendingPathComponent("Library/Caches")
        for name in ["io.example.Orchid", "io.example.orchid.ShipIt", "io.example.Orchid.backup"] {
            try FileManager.default.createDirectory(at: parent.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let places = GrowthWatch.places(home: home, owners: ["io.example.Orchid": "Orchid Studio"])
        #expect(places.count == 3 && Set(places.map(\.name)).count == 3)
        #expect(places.first { $0.url.lastPathComponent.hasSuffix(".ShipIt") }?.name.contains("Orchid Studio") == true)
        #expect(places.first { $0.url.lastPathComponent.hasSuffix(".backup") }?.name == "io.example.Orchid.backup")
    }

    @Test func twoPlacesNeverShareAName() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("growth-names-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        for path in [".claude", "Library/Application Support/Claude", ".codex", "Library/Application Support/Codex",
                     ".android", "Library/Android", ".cache/uv", "Library/Caches/uv"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let names = GrowthWatch.places(home: home, owners: [:]).map(\.name)
        #expect(Set(names).count == names.count, "\(names)")
    }

    @Test func aFolderIsSizedWithoutFollowingLinksOrCountingAFileTwice() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sizer-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let inside = root.appendingPathComponent("inside"), outside = root.appendingPathComponent("outside")
        for folder in [inside, outside] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data(repeating: 1, count: 1_000_000).write(to: inside.appendingPathComponent("a"))
        try Data(repeating: 1, count: 4_000_000).write(to: outside.appendingPathComponent("b"))
        try FileManager.default.linkItem(at: inside.appendingPathComponent("a"), to: inside.appendingPathComponent("again"))
        try FileManager.default.createSymbolicLink(at: inside.appendingPathComponent("link"), withDestinationURL: outside)
        let measured = FolderSizer.allocated(inside, deadline: Date().addingTimeInterval(10))
        #expect(measured.bytes >= 1_000_000 && measured.bytes < 2_000_000)
        #expect(measured.complete && measured.finished)
        #expect(!FolderSizer.allocated(inside, deadline: .distantPast).finished)
        #expect(!FolderSizer.allocated(root.appendingPathComponent("missing"), deadline: .distantFuture).complete)
        // Something that can never be opened leaves the size "at least", but the walk still finished: it reads the
        // same way next time, so it can be compared.
        let locked = inside.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0])
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        let partly = FolderSizer.allocated(inside, deadline: Date().addingTimeInterval(10))
        #expect(!partly.complete && partly.finished)
    }
}
