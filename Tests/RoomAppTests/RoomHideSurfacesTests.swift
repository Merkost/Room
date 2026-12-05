import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

/// What Hide takes out of the words, figures and shapes drawn outside a plain masked label.
@MainActor
struct RoomHideSurfacesTests {
    private let hide = RoomHideState(isOn: true)
    private let gb: Int64 = 1_000_000_000

    private func hasDigit(_ text: String) -> Bool { text.contains(where: \.isNumber) }

    @Test func menuBarItemDrawsAndSaysNoFigure() {
        let input = RoomMenuBarInput(value: .both, layout: .stacked, memoryUsedBytes: 16_200_000_000,
                                     memoryTotalBytes: 32 * gb, pressure: .normal, diskFreeBytes: 41 * gb,
                                     diskCapacityBytes: 494 * gb, goalBytes: 50 * gb)
        let plain = RoomMenuBarPresentation.make(input, format: .fixtureGigabytes)
        let hidden = plain.hiding(hide)
        #expect(!hasDigit(hidden.title))
        #expect(hidden.stackedLines?.allSatisfy { !hasDigit($0.text) } == true)
        #expect(hidden.accessibilityValue == "hidden")
        #expect(hidden.toolTip == "Room · hidden")
        #expect(plain.diskUsed != nil && hidden.diskUsed == nil, "the ring's fill would say how full the disk is")
        #expect(plain.hiding(.off) == plain)
        #expect(plain.hiding(RoomHideState(isOn: true, isPeeking: true)) == plain)
    }

    @Test func popupMemoryAndDockPeekSayNoFigure() {
        let input = RoomMenuBarInput(value: .memory, memoryUsedBytes: 16 * gb, memoryTotalBytes: 32 * gb, pressure: .normal)
        let popup = RoomPopoverPresentation.make(input: input, diskCapacityBytes: 0, format: .fixtureGigabytes,
                                                 formatSize: RoomFormat.gb)
        #expect(!hasDigit(popup.memory.spoken(hidden: true)))
        #expect(popup.memory.spoken(hidden: false) == popup.memory.accessibilityLabel)
        let values = RoomPlaceValue.Input(memoryUsedBytes: 16 * gb)
        #expect(!hasDigit(RoomPlacePeek.sentence(.memory, values, hide: hide, size: RoomFormat.gb)))
        #expect(hasDigit(RoomPlacePeek.sentence(.memory, values, size: RoomFormat.gb)))
    }

    @Test func barsAndRoomsDoNotGiveSizesAway() {
        #expect(RoomDotBar.count(40 * gb, hidden: true) == 0)
        #expect(RoomDotBar.count(4 * gb) == 4)
        let plan = RoomOverviewFloorPlan.make(kinds: [("developer", 300), ("media", 20)], notMappedBytes: 0,
                                              freeBytes: 64 * gb, capacityBytes: 494 * gb)
        let areas = RoomOverviewFloorPlan.frames(plan.rooms, in: CGSize(width: 600, height: 300), gap: 0, hidden: true)
            .values.map { $0.width * $0.height }
        #expect(areas.count == 3 && areas.allSatisfy { abs($0 - 60_000) < 1 })
    }

    @Test func notesAndSupportingLinesAreMaskedOnlyWhenTheyHoldASize() {
        func words(_ change: RoomVolumeChange) -> RoomOverviewWords {
            RoomOverviewWords.make(freeBytes: 64 * gb, capacityBytes: 494 * gb, goalBytes: nil, cachesChecked: true,
                                   change: change)
        }
        #expect(words(.since(label: "Monday", usedBytes: -8 * gb)).noteHasSize)
        #expect(!words(.since(label: "Monday", usedBytes: 0)).noteHasSize)
        #expect(!words(.tracking).noteHasSize)
        #expect(RoomDeveloperPage.make(headline: .init(unreferenced: gb), worktreesBytes: 0, projects: 2).supportingHasSize)
        #expect(!RoomDeveloperPage.make(headline: .init(), worktreesBytes: 0, projects: 2).supportingHasSize)
    }

    @Test func developerNamesNoProject() {
        let label = RoomDeveloperWords.rowLabel(name: "studio", summary: "Node · node_modules", meta: "3 GB to clear",
                                                hidden: true)
        #expect(!label.contains("studio") && !hasDigit(label))
        #expect(RoomDeveloperWords.progress("Measuring studio…", hidden: true) == "Measuring build folders…")
        #expect(RoomDeveloperWords.progress("Measuring studio…", hidden: false) == "Measuring studio…")
        #expect(RoomDeveloperWords.progress("Scanning devices…", hidden: true) == "Scanning devices…")
        let branch = RoomDeveloperLargestRow(id: "w", name: "tree", meta: "feat/secret", bytes: gb, path: nil, metaIsName: true)
        #expect(!RoomHideMask.display(branch.meta ?? "", kind: branch.metaMask, hide: hide).contains("secret"))
    }

    @Test func placesAppsAndFoldersAreNotNamed() {
        #expect(RoomCachesPlaceWords.note(loss: "Downloads again", rest: "Slack", hidden: true) == "Downloads again")
        #expect(!RoomCachesPlaceWords.label("Slack", note: "Downloads again", hidden: true).contains("Slack"))
        #expect(!RoomMemoryPage.appLabel("Slack", selected: false, hidden: true).contains("Slack"))
        #expect(RoomMemoryPage.appValue(gb, hidden: true) == "size hidden")
        #expect(RoomMemoryPage.appValue(nil, hidden: true) == "Not measured")
        #expect(RoomFolderAccessWords.name("Clients", hidden: true) == "this folder")
        #expect(RoomFolderAccessWords.pickerName("Clients", index: 1, hidden: true) == "Folder 2")
        let folder = SpaceReport.folderPrefix + "Clients"
        #expect(!RoomSpaceWords.actionLabel(.diskMap, part: folder, title: "Clients", hidden: true).contains("Clients"))
        #expect(RoomSpaceWords.actionLabel(.diskMap, part: "media", title: "Media", hidden: true) == "Open Disk Map for Media")
    }

    @Test func reviewSaysRebuildableOnlyWhenEverythingComesBack() {
        #expect(RoomReviewWords.comesBack([.rebuilds, .downloadsAgain]))
        #expect(!RoomReviewWords.comesBack([.rebuilds, RoomLoss.ofRule("simulator-logs")]))
        #expect(!RoomReviewWords.comesBack([.unknown]))
        #expect(!RoomReviewWords.comesBack([]))
        #expect(RoomReviewWords.body(.caches, comesBack: true).hasPrefix("Rebuildable caches."))
        #expect(!RoomReviewWords.body(.caches).contains("Rebuildable"))
        #expect(!RoomReviewWords.body(.cachesInFolder).contains("Rebuildable"))
    }

    @Test func reviewRowSpeaksItsSizeAndHowTheMoveWent() {
        #expect(RoomReviewWords.rowValue(size: "3 GB", selected: true, partial: false, saved: true, kept: false,
                                         hidden: false) == "Selected, 3 GB, Saved in receipt")
        #expect(RoomReviewWords.rowValue(size: "3 GB", selected: true, partial: true, saved: false, kept: true,
                                         hidden: true) == "Some items selected, size hidden, Kept")
    }
}
