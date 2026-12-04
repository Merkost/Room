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
        case .worktrees: "Copies made by git"
        }
    }
}

extension RoomDeveloperPage {
    /// What Developer shows before its first scan.
    @MainActor static var preview: [RoomPreviewRooms.Part] {
        #if ROOM_APP_STORE
        let kinds = Kind.allCases.filter { $0 != .worktrees }
        #else
        let kinds = Kind.allCases
        #endif
        return kinds.map { .init(title: $0.title, detail: $0.promise, glyph: $0.glyph, color: $0.color) }
    }
}
