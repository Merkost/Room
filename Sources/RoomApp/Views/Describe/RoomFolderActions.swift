import AppKit
import RoomCore
import SwiftUI

/// A LaunchServices result, verified on disk for this action.
typealias RoomOwnerApp = InstalledFolderOwners.OpenableApp

nonisolated extension RoomOwnerApp {
    static func identifiers(for folder: String) -> [String] {
        InstalledFolderOwners.lookupIdentifiers(for: folder)
    }

    static func find(for folder: String, verifiedID: String? = nil, subject: FolderSubject? = nil,
                     lookup: (String) -> URL?) -> RoomOwnerApp? {
        let ids = verifiedID.map { [$0] } ?? identifiers(for: folder)
        for id in ids {
            guard let url = lookup(id), let app = InstalledFolderOwners.openableApp(at: url, matching: id, subject: subject)
            else { continue }
            return app
        }
        return nil
    }

    @concurrent
    static func resolve(_ url: URL, subject: FolderSubject?) async -> RoomOwnerApp? {
        guard let subject, subject.allowsOwnerLookup, !Task.isCancelled else { return nil }
        return find(for: url.lastPathComponent, verifiedID: subject.ownerBundleID, subject: subject,
                    lookup: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) })
    }
}

/// Where to go from a folder Room leaves alone: the Disk Map where it can be ticked there, else Finder, and the app that
/// made it. None of them changes anything.
struct RoomFolderActions: View {
    let url: URL
    let subject: FolderSubject?
    var showOnMap: (() -> Void)?
    @Environment(\.roomAccent) private var accent
    @State private var owner: RoomOwnerApp?

    var body: some View {
        HStack(spacing: RoomTokens.Space.group) {
            if let showOnMap {
                Button("Show on the Disk Map", action: showOnMap).roomLink(accent)
            } else {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .roomLink(accent)
            }
            if let owner {
                Button("Open \(owner.name)") {
                    Task {
                        let current = await RoomOwnerApp.resolve(url, subject: subject)
                        guard self.owner == owner, !Task.isCancelled else { return }
                        guard current == owner else { self.owner = current; return }
                        do {
                            _ = try await NSWorkspace.shared.openApplication(at: owner.url,
                                                                            configuration: NSWorkspace.OpenConfiguration())
                        } catch {
                            if self.owner == owner { self.owner = nil }
                        }
                    }
                }
                .roomLink(accent)
                .accessibilityIdentifier("RoomOpenOwner")
            }
        }
        .task(id: subject) {
            owner = nil
            let resolved = await RoomOwnerApp.resolve(url, subject: subject)
            if !Task.isCancelled { owner = resolved }
        }
    }
}
