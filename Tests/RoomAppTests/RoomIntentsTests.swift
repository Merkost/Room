import Testing
@testable import RoomApp

struct RoomIntentsTests {
    @Test func freeSpaceIsSaidUnlessSizesAreHidden() {
        let format: (Int64) -> String = { "\($0 / 1_000_000_000) GB" }
        #expect(RoomIntentWords.freeSpace(free: 42_000_000_000, capacity: 500_000_000_000, hidden: false, format: format)
                == "42 GB free of 500 GB.")
        #expect(RoomIntentWords.freeSpace(free: 42_000_000_000, capacity: 500_000_000_000, hidden: true, format: format)
                == "Sizes are hidden in Room.")
        #expect(RoomIntentWords.freeSpace(free: nil, capacity: nil, hidden: false, format: format)
                == "Room can’t read free space right now.")
    }

    @Test func everyScreenOpensWhereItsLinkDoes() {
        for screen in RoomIntentScreen.allCases {
            #expect(RoomURLRoute.link(for: screen.destination) != nil, "\(screen)")
        }
        #expect(RoomIntentScreen.cleanUp.destination == .clean)
        #expect(RoomURLRoute.maxFreeGigabytes == 100_000, "Make Room's parameter range repeats this as a literal")
    }
}
