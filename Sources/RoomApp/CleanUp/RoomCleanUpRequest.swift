import Foundation

/// What a door into Clean Up asks for. None of them changes a tick.
nonisolated enum RoomCleanUpRequest: Equatable, Sendable {
    /// The free space to end up with. Nil only shows Clean Up.
    case amount(Int64?)
    /// Press Review there. Only Overview's button asks for it.
    case review
    #if !ROOM_APP_STORE
    /// Go through the big files there, one card at a time.
    case oneByOne
    #endif
}

extension RoomURLRoute {
    /// Any app can open a link, so one only shows a place or fills in the amount.
    @MainActor func follow(navigation: RoomWindowNavigation, insights: RoomInsightsModel) {
        switch self {
        case .open(let destination): navigation.select(destination)
        case .makeRoom(let freeBytes): insights.requestedCleanUp = .amount(freeBytes)
        }
    }
}
