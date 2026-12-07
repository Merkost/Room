import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct RoomFolderDropTarget: ViewModifier {
    let insights: RoomInsightsModel
    let delivery: RoomDockFolderDelivery?
    let acceptsWindowDrop: Bool
    let acceptsDockDrop: Bool
    let didMap: () -> Void

    @Environment(\.roomAccent) private var accent
    @State private var hover: Hover?
    @State private var hoverURL: URL?
    @State private var refusal: RoomFolderDrop.Refusal?

    func body(content: Content) -> some View {
        content
            .onDrop(of: [.fileURL], delegate: Target(enabled: acceptsWindowDrop && insights.canChooseDiskLocation,
                hover: $hover, hoverURL: $hoverURL, receive: receiveWindowDrop, reject: { refusal = $0 }))
            .overlay {
                if let hover { highlight(hover).allowsHitTesting(false) }
            }
            .task(id: hoverURL) {
                guard let hoverURL else { return }
                let result = await RoomFolderDrop.validate([hoverURL], checksReadability: false)
                // Access can arrive with the drop. A permission failure during hover is inconclusive.
                if !Task.isCancelled, result == .failure(.notFolder) { hover = .refused(.notFolder) }
            }
            .onChange(of: delivery?.pending, initial: true) { _, _ in
                guard let urls = delivery?.take() else { return }
                guard acceptsDockDrop else {
                    urls.forEach { $0.stopAccessingSecurityScopedResource() }
                    refusal = .busy
                    return
                }
                receive(urls, fromDock: true)
            }
            .alert("Can’t map the folder", isPresented: Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } })) {
                Button("OK", role: .cancel) { refusal = nil }
            } message: {
                Text(refusal?.message ?? "")
            }
    }

    private func receiveWindowDrop(_ urls: [URL]) {
        guard !urls.isEmpty else { refusal = .unreadable; return }
        receive(urls, fromDock: false)
    }

    private func receive(_ urls: [URL], fromDock: Bool) {
        Task {
            if let reason = await insights.mapDroppedFolder(urls, implicitlyScoped: fromDock) {
                refusal = reason
            } else {
                didMap()
            }
        }
    }

    private func highlight(_ hover: Hover) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: RoomTokens.Screen2.sheetRadius)
                .strokeBorder(hover.isMapping ? accent.text : RoomTokens.Surface.line2,
                              lineWidth: RoomTokens.OverviewPlan.elevatedWall)
                .padding(RoomTokens.Space.tight)
                .accessibilityHidden(true)
            HStack(spacing: RoomTokens.Space.row) {
                Image(systemName: hover.isMapping ? "folder" : "exclamationmark.circle")
                    .accessibilityHidden(true)
                switch hover {
                case .map(let name):
                    if let name {
                        Text("Map")
                        RoomMaskable("“\(name)”", kind: .name).lineLimit(1).truncationMode(.middle)
                    } else {
                        Text("Map folder")
                    }
                case .refused(let reason): Text(reason.message)
                }
            }
            .font(RoomTokens.Typography.section)
            .foregroundStyle(RoomTokens.Ink.graphite)
            .padding(RoomTokens.Space.group)
            .background(RoomTokens.Surface.group, in: Capsule())
            .overlay(Capsule().strokeBorder(RoomTokens.Surface.line2))
            .padding(.horizontal, RoomTokens.Space.breath1)
            .accessibilityElement(children: .combine)
        }
    }

    private enum Hover {
        case map(String?), refused(RoomFolderDrop.Refusal)

        var isMapping: Bool { if case .map = self { true } else { false } }
    }

    private struct Target: DropDelegate {
        let enabled: Bool
        @Binding var hover: Hover?
        @Binding var hoverURL: URL?
        let receive: @MainActor @Sendable ([URL]) -> Void
        let reject: (RoomFolderDrop.Refusal) -> Void

        func dropEntered(info: DropInfo) {
            if !enabled { hover = .refused(.busy); return }
            let items = NSPasteboard(name: .drag).pasteboardItems ?? []
            guard items.count <= 1 else { hover = .refused(.multiple); return }
            // The URL spelling is available during hover. Request the scoped object only when dropped.
            let url = items.first?.string(forType: .fileURL).flatMap { URL(string: $0) }
            let name = url.map { $0.lastPathComponent.isEmpty ? $0.path : $0.lastPathComponent }
            hover = .map(name)
            hoverURL = url
        }

        func dropExited(info: DropInfo) { hover = nil; hoverURL = nil }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            DropProposal(operation: hover?.isMapping == true && enabled ? .copy : .forbidden)
        }

        func performDrop(info: DropInfo) -> Bool {
            defer { hover = nil; hoverURL = nil }
            guard enabled else { return false }
            let providers = info.itemProviders(for: [.fileURL])
            let pasteboard = NSPasteboard(name: .drag)
            guard providers.count <= 1, (pasteboard.pasteboardItems?.count ?? 0) <= 1 else {
                reject(.multiple)
                return false
            }
            let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            if let urls, !urls.isEmpty {
                receive(urls)
                return true
            }
            guard let provider = providers.first else { receive([]); return false }
            let receive = receive
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                Task { @MainActor in receive(url.map { [$0] } ?? []) }
            }
            return true
        }
    }
}
