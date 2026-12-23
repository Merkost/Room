import Testing
@testable import RoomApp
@testable import RoomCore

@MainActor struct RoomDeveloperPageTests {
    @Test func headlineAddsEveryPartAndNamesWhatNothingUses() {
        let headline = RoomDeveloperHeadline(inUse: 85_000_000_000, unreferenced: 14_000_000_000,
                                             devices: 27_000_000_000, toolStorage: 20_000_000_000, aiTools: 28_000_000_000)
        let page = RoomDeveloperPage.make(headline: headline, worktreesBytes: 6_000_000_000, projects: 5)
        #expect(page.headline == RoomHeadline(figure: "180 GB", words: "of developer files"))
        #expect(page.supporting == "14 GB with no references found")
        #expect(page.parts.map(\.kind) == [.projects, .devices, .storage, .aiTools, .worktrees])
    }

    @Test func emptyPartsAreLeftOutAndNothingIsNotZeroGigabytes() {
        let page = RoomDeveloperPage.make(headline: .init(), worktreesBytes: 0, projects: 1)
        #expect(page.parts.isEmpty && page.headline.figure == nil && page.supporting == "1 project")
    }

    @Test func theListOpenIsTheChosenRoomWhileItIsThere() {
        let page = RoomDeveloperPage.make(headline: .init(devices: 5_000_000_000), worktreesBytes: 0, projects: 2)
        #expect(page.rooms.map(\.kind) == [.devices, .projects], "projects keep a room: versions and other folders are in its list")
        #expect(page.shown(nil) == .devices && page.shown(.projects) == .projects && page.shown(.worktrees) == .devices)
    }

    @Test func chipsCountProjectsPerVersionAndFlagUnusedOnes() {
        let projects = [
            DeveloperProject(root: "/p/a", name: "a", gradle: ("8.7", "bin"), kotlin: "2.0"),
            DeveloperProject(root: "/p/b", name: "b", gradle: ("8.7", "all")),
            DeveloperProject(root: "/p/c", name: "c", gradle: ("8.2", "bin")),
        ]
        let old = DeveloperToolchainResource(path: "/g/8.0-bin", kind: .gradle, version: "8.0-bin",
                                             bytes: 1_200_000_000, partial: false)
        let summary = RoomDeveloperRooms.summarize(projects: projects, artifacts: [old], scanPartial: false)
        let chips = RoomDeveloperVersionChip.make(projects: projects, summary: summary)
        #expect(chips.map(\.label) == ["Gradle 8.7", "Gradle 8.2", "Kotlin 2.0", "Gradle 8.0"])
        #expect(chips.first?.detail == "2 projects" && chips.first?.projects == ["a", "b"])
        #expect(chips.last?.unused == true && chips.last?.detail == "No references found · \(RoomFormat.gb(1_200_000_000))")
    }
}

extension RoomDeveloperPageTests {
    @Test func worktreeBuildsComeAfterOldBuildsAndBeforeUnusedVersions() {
        let headline = RoomDeveloperHeadline(unreferenced: 14_000_000_000)
        func page(_ clearable: Int64) -> RoomDeveloperPage {
            RoomDeveloperPage.make(headline: headline, worktreesBytes: 22_000_000_000, projects: 2,
                                   clearable: clearable, worktreeBuilds: 12_000_000_000)
        }
        #expect(page(6_000_000_000).supporting == "\(RoomFormat.gb(6_000_000_000)) of it is old builds")
        #expect(page(0).supporting == "\(RoomFormat.gb(12_000_000_000)) of it is builds in worktrees")
        #expect(page(0).supportingHasSize)
    }

    @Test func aPartlyMeasuredWorktreeMakesTheTotalALowerBound() {
        let page = RoomDeveloperPage.make(headline: .init(), worktreesBytes: 2_000_000_000, projects: 0,
                                          worktreesPartial: true)
        #expect(page.headline.figure == RoomFormat.lowerBound(2_000_000_000))
    }

    @Test func theNoteNamesTicksInAListThatIsNotShowing() {
        func note(_ shown: RoomDeveloperPage.Kind, _ projects: Int, _ worktrees: Int, hidden: Bool = false) -> String? {
            RoomDeveloperWords.reviewNote(shown: shown, projects: projects, worktrees: worktrees, hidden: hidden)
        }
        #expect(note(.devices, 2, 1) == "Review 2 projects and 1 worktree")
        #expect(note(.devices, 1, 0) == "Review 1 project")
        #expect(note(.devices, 0, 3) == "Review 3 worktrees")
        #expect(note(.projects, 2, 0) == nil && note(.worktrees, 0, 2) == nil && note(.devices, 0, 0) == nil)
        #expect(note(.projects, 2, 1) == "Review 2 projects and 1 worktree")
        #expect(note(.devices, 2, 1, hidden: true) == "Review selected projects and worktrees")
        #expect(note(.devices, 0, 1, hidden: true) == "Review selected worktrees")
        #expect(note(.devices, 2, 0, hidden: true) == "Review selected projects")
    }
}
