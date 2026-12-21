import SwiftUI

extension RoomDeveloperPage.Kind {
    var color: Color {
        switch self {
        case .projects: RoomTokens.Kind.developer.mark
        case .devices: RoomTokens.Kind.apps.mark
        case .storage: RoomTokens.Kind.archives.mark
        case .aiTools: RoomTokens.Kind.media.mark
        case .worktrees: RoomTokens.Kind.documents.mark
        }
    }

    var glyph: RoomGlyph {
        switch self {
        case .projects: .folder
        case .devices: .phone
        case .storage: .box
        case .aiTools: .spark
        case .worktrees: .branch
        }
    }

    var promise: String {
        switch self {
        case .projects: "Builds you can make again"
        case .devices: "Simulators and emulators"
        case .storage: "Gradle, npm, Homebrew"
        case .aiTools: "Models, caches, sessions"
        case .worktrees: "Git checkouts and identical assets"
        }
    }
}

extension RoomDeveloperPage {
    static var scanKinds: [Kind] {
        #if ROOM_APP_STORE
        Kind.allCases.filter { $0 != .worktrees }
        #else
        Kind.allCases
        #endif
    }
}
