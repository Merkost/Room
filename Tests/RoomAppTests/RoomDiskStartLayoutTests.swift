import Foundation
import Testing
@testable import RoomApp

@Suite struct RoomDiskStartLayoutTests {
    @Test(arguments: 2...6) func roomsTileTheWholeMapWithoutOverlap(count: Int) {
        let frames = RoomDiskStartLayout.frames(count: count)
        #expect(frames.count == count)
        let area = frames.reduce(0) { $0 + $1.width * $1.height }
        #expect(abs(area - 1) < 0.001)
        for (index, frame) in frames.enumerated() {
            for other in frames.dropFirst(index + 1) {
                let shared = frame.intersection(other)
                #expect(shared.isNull || shared.width * shared.height < 0.001)
            }
        }
    }

    @Test func aLonePlaceAndThePlannedRoomsTileTheMap() {
        let all = RoomDiskStartLayout.frames(count: 1) + RoomDiskStartLayout.planned
        #expect(abs(all.reduce(0) { $0 + $1.width * $1.height } - 1) < 0.001)
    }

    @Test func foldersBeyondTheRoomsStayInTheMenu() {
        #expect(RoomDiskStartLayout.shown(folders: 2, fixed: 3) == 2)
        #expect(RoomDiskStartLayout.shown(folders: 9, fixed: 3) == 3)
        #expect(RoomDiskStartLayout.shown(folders: 9, fixed: 1) == 5)
        #expect(RoomDiskStartLayout.shown(folders: 4, fixed: 7) == 0)
    }
}
