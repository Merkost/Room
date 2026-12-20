import Testing
@testable import RoomApp

/// Moving folders to Trash from the Disk Map, Clean Up or Sort exists only in the direct edition.
@MainActor
struct RoomEditionGateTests {
    @Test func folderMovesAreOnlyAvailableInTheDirectEdition() {
        #if ROOM_APP_STORE
        #expect(!RoomFolderTrashModel.isAvailable)
        #else
        #expect(RoomFolderTrashModel.isAvailable)
        #endif
    }
}
