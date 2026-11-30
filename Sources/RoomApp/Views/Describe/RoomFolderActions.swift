import AppKit
import SwiftUI

/// The installed app a folder is named after, as LaunchServices knows it.
nonisolated struct RoomOwnerApp: Equatable, Sendable {
    let name: String
    let url: URL

    /// The folder's name as a bundle identifier, then with trailing parts dropped down to three ("…VSCode.ShipIt").
    static func identifiers(for folder: String) -> [String] {
        var parts = folder.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, !folder.contains(" "), parts.allSatisfy({ !$0.isEmpty }) else { return [] }
        var result = [folder]
        while parts.count > 3 {
            parts.removeLast()
            result.append(parts.joined(separator: "."))
        }
        return result
    }

    /// Nil unless LaunchServices finds an app a person could open: not a helper inside another app, nor a background one.
    static func find(for folder: String, lookup: (String) -> URL?,
                     isBackgroundOnly: (URL) -> Bool = RoomOwnerApp.runsOnlyInBackground) -> RoomOwnerApp? {
        for identifier in identifiers(for: folder) {
            guard let url = lookup(identifier), url.pathExtension.lowercased() == "app",
                  !url.deletingLastPathComponent().pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") }),
                  !isBackgroundOnly(url) else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            return RoomOwnerApp(name: name, url: url)
        }
        return nil
    }

    static func runsOnlyInBackground(_ url: URL) -> Bool {
        let info = Bundle(url: url)?.infoDictionary
        return ["LSBackgroundOnly", "LSUIElement"].contains { key in
            (info?[key] as? Bool) == true || ["1", "YES"].contains(info?[key] as? String ?? "")
        }
    }
}

/// Where to go from a folder Room leaves alone: Finder, or the app that made it. Neither changes anything.
struct RoomFolderActions: View {
    let url: URL
    @Environment(\.roomAccent) private var accent
    @State private var owner: RoomOwnerApp?

    var body: some View {
        HStack(spacing: RoomTokens.Space.group) {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                .roomLink(accent)
            if let owner {
                Button("Open \(owner.name)") {
                    NSWorkspace.shared.openApplication(at: owner.url, configuration: NSWorkspace.OpenConfiguration())
                }
                .roomLink(accent)
                .accessibilityIdentifier("RoomOpenOwner")
            }
        }
        .task(id: url) {
            owner = RoomOwnerApp.find(for: url.lastPathComponent,
                                      lookup: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) })
        }
    }
}
