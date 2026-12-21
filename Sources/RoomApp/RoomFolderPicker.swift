import AppKit
import Foundation

nonisolated struct RoomFolderShortcut: Sendable {
    let title: String
    let url: URL
}

/// Native folder approval uses one presenter across storage and developer reviews.
@MainActor
final class RoomNativeFolderPicker: NSObject {
    static let shared = RoomNativeFolderPicker()
    private var panel: NSOpenPanel?
    private var locations: [RoomFolderShortcut] = []
    var isPresenting: Bool { panel != nil }

    func choose(title: String, message: String, prompt: String, initialURL: URL?, allowsFiles: Bool = false,
                treatsFilePackagesAsDirectories: Bool = false, shortcuts: [RoomFolderShortcut] = []) async -> URL? {
        guard panel == nil else { panel?.makeKeyAndOrderFront(nil); return nil }
        return await withCheckedContinuation { continuation in
            let chooser = NSOpenPanel()
            panel = chooser
            chooser.title = title
            chooser.message = message
            chooser.prompt = prompt
            chooser.canChooseDirectories = true
            chooser.canChooseFiles = allowsFiles
            chooser.treatsFilePackagesAsDirectories = treatsFilePackagesAsDirectories
            chooser.allowsMultipleSelection = false
            chooser.canCreateDirectories = false
            chooser.showsHiddenFiles = true
            chooser.directoryURL = initialURL
            if !shortcuts.isEmpty {
                locations = shortcuts
                let buttons = shortcuts.enumerated().map { index, location in
                    let button = NSButton(title: location.title, target: self, action: #selector(goToFolder(_:)))
                    button.tag = index
                    button.bezelStyle = .rounded
                    return button
                }
                let links = NSStackView(views: buttons)
                links.orientation = .horizontal
                links.setFrameSize(links.fittingSize)
                chooser.accessoryView = links
                chooser.isAccessoryViewDisclosed = true
            }
            let completion: @MainActor (NSApplication.ModalResponse) -> Void = { [weak self, weak chooser] response in
                self?.panel = nil
                self?.locations.removeAll()
                continuation.resume(returning: response == .OK ? chooser?.url : nil)
            }
            if var presenter = NSApp.windows.first(where: { $0.identifier?.rawValue == "RoomPrimaryWindow" && $0.isVisible }) {
                while let attached = presenter.attachedSheet { presenter = attached }
                chooser.beginSheetModal(for: presenter, completionHandler: completion)
            } else { chooser.begin(completionHandler: completion) }
        }
    }

    @objc private func goToFolder(_ button: NSButton) {
        guard locations.indices.contains(button.tag) else { return }
        panel?.directoryURL = locations[button.tag].url
    }
}
