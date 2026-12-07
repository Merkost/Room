import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension EnvironmentValues {
    @Entry var roomAcceptsFolderDrop = false
}

struct RoomFolderDropTarget: ViewModifier {
    let insights: RoomInsightsModel
    let delivery: RoomDockFolderDelivery?
    let windowContext: RoomCommandWindowContext?
    let isRoomBusy: @MainActor () -> Bool

    @Environment(\.roomAccent) private var accent
    @State private var hover: Hover?
    @State private var hoverURL: URL?
    @State private var refusal: RoomFolderDrop.Refusal?
    @State private var waitingForSheet = false

    private var canAcceptDrop: Bool { insights.canChooseDiskLocation && !isRoomBusy() }

    func body(content: Content) -> some View {
        content
            .environment(\.roomAcceptsFolderDrop, canAcceptDrop)
            .onDrop(of: [.fileURL], delegate: Target(canAcceptDrop: { canAcceptDrop },
                hover: $hover, hoverURL: $hoverURL, receive: receive, reject: reject))
            .overlay {
                if let hover { highlight(canAcceptDrop ? hover : .refused(.busy)).allowsHitTesting(false) }
            }
            .task(id: hoverURL) {
                guard let hoverURL else { return }
                let result = await RoomFolderDrop.validate([hoverURL], checksReadability: false)
                // Access can arrive with the drop. A permission failure during hover is inconclusive.
                if !Task.isCancelled, result == .failure(.notFolder) { hover = .refused(.notFolder) }
            }
            .onChange(of: delivery?.pending, initial: true) { _, _ in
                guard let urls = delivery?.take() else { return }
                receive(urls, implicitlyScoped: true)
            }
            .onChange(of: windowContext?.window) { _, window in
                if window != .modal { waitingForSheet = false }
            }
            .alert("Can’t map the folder", isPresented: Binding(get: { refusal != nil && !waitingForSheet },
                                                               set: { if !$0 { refusal = nil } })) {
                Button("OK", role: .cancel) { refusal = nil }
            } message: {
                Text(refusal?.message ?? "")
            }
    }

    private func reject(_ reason: RoomFolderDrop.Refusal) {
        waitingForSheet = windowContext != nil && RoomCommandWindowContext.current == .modal
        if waitingForSheet { AccessibilityNotification.Announcement(reason.message).post() }
        refusal = reason
    }

    private func receive(_ urls: [URL], implicitlyScoped: Bool) {
        guard !urls.isEmpty else { reject(.unreadable); return }
        Task {
            if let reason = await insights.mapDroppedFolder(urls, implicitlyScoped: implicitlyScoped, isRoomBusy: isRoomBusy) {
                reject(reason)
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
                        HStack(spacing: 0) {
                            Text("“").accessibilityHidden(true)
                            RoomMaskable(name, kind: .name).lineLimit(1).truncationMode(.middle)
                            Text("”").accessibilityHidden(true)
                        }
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
        let canAcceptDrop: () -> Bool
        @Binding var hover: Hover?
        @Binding var hoverURL: URL?
        let receive: @MainActor @Sendable ([URL], Bool) -> Void
        let reject: (RoomFolderDrop.Refusal) -> Void

        func dropEntered(info: DropInfo) {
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
            DropProposal(operation: hover?.isMapping == true && canAcceptDrop() ? .copy : .forbidden)
        }

        func performDrop(info: DropInfo) -> Bool {
            defer { hover = nil; hoverURL = nil }
            guard canAcceptDrop() else { reject(.busy); return false }
            let providers = info.itemProviders(for: [.fileURL])
            let pasteboard = NSPasteboard(name: .drag)
            guard providers.count <= 1, (pasteboard.pasteboardItems?.count ?? 0) <= 1 else {
                reject(.multiple)
                return false
            }
            let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            if let urls, !urls.isEmpty {
                receive(urls, true)
                return true
            }
            guard let provider = providers.first else { reject(.unreadable); return false }
            let receive = receive
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let deliveredURL = item as? URL
                let url = deliveredURL ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                let implicitlyScoped = deliveredURL != nil
                Task { @MainActor in receive(url.map { [$0] } ?? [], implicitlyScoped) }
            }
            return true
        }
    }
}
