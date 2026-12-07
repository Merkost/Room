import AppKit
import QuickLook
import SwiftUI

nonisolated struct RoomQuickLookAction: Equatable {
    let rowID: UUID
    let target: RoomPreviewTarget
    let perform: @MainActor () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rowID == rhs.rowID && lhs.target == rhs.target
    }
}

extension FocusedValues {
    @Entry var roomQuickLookAction: RoomQuickLookAction?
}

extension View {
    func roomQuickLook(_ url: URL?) -> some View {
        roomQuickLook(url) { EmptyView() }
    }

    func roomQuickLook<Menu: View>(_ url: URL?, focusRow: Bool = false, @ViewBuilder menu: () -> Menu) -> some View {
        modifier(RoomQuickLook(url: url, focusRow: focusRow, menu: menu()))
    }
}

private struct RoomQuickLook<Menu: View>: ViewModifier {
    let url: URL?
    let focusRow: Bool
    let menu: Menu
    @Environment(\.roomHide) private var hide
    @State private var rowID = UUID()
    @State private var checked: RoomPreviewTarget?
    @State private var pending: UUID?
    @State private var preview: RoomPreviewAccess?
    @State private var hovering = false

    private var target: RoomPreviewTarget? {
        guard url?.hasDirectoryPath != true else { return nil }
        return RoomPreviewTarget(url: url, hide: hide)
    }

    private struct Opening: Equatable {
        let target: RoomPreviewTarget?
        let id: UUID?
    }

    func body(content: Content) -> some View {
        let target = target
        let available = target != nil && checked == target
        let action: RoomQuickLookAction? = if let target, available {
            RoomQuickLookAction(rowID: rowID, target: target, perform: open)
        } else { nil }
        return row(content, available: available)
            .onKeyPress(keys: [.space, "y"], phases: [.down, .repeat]) { press in
                guard available, (press.key == .space && press.modifiers.isEmpty)
                    || (press.key == "y" && press.modifiers == .command) else { return .ignored }
                if press.phase == .down { open() }
                return .handled
            }
            .focusedValue(\.roomQuickLookAction, action)
            .onHover { hovering = $0 }
            .background {
                if hovering && available {
                    RoomQuickLookHoverKeys(open: open).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .contextMenu {
                if available { Button("Quick Look", action: open) }
                menu
            }
            .accessibilityActions {
                if available { Button("Quick Look", action: open) }
            }
            .quickLookPreview(Binding(get: { target == nil ? nil : preview?.url },
                                      set: { if $0 == nil { preview = nil } }))
            .task(id: target) {
                checked = nil
                guard let target, await target.openIfEligible() != nil, !Task.isCancelled else { return }
                checked = target
            }
            .task(id: Opening(target: target, id: pending)) {
                guard pending != nil, let target else { return }
                let access = await target.openIfEligible()
                guard !Task.isCancelled else { return }
                pending = nil
                if let access { preview = access } else { checked = nil }
            }
            .onChange(of: target) { _, _ in
                pending = nil
                preview = nil
            }
            .onDisappear {
                pending = nil
                preview = nil
            }
    }

    @ViewBuilder private func row(_ content: Content, available: Bool) -> some View {
        if focusRow { content.focusable(available) } else { content }
    }

    private func open() {
        guard let target, checked == target, pending == nil else { return }
        pending = UUID()
    }
}

/// SwiftUI sends key presses to the focused view. A local monitor covers the row under the pointer in the same
/// window, leaving other windows and text editing alone.
private struct RoomQuickLookHoverKeys: NSViewRepresentable {
    let open: () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) { view.open = open }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    final class MonitorView: NSView {
        var open: (() -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, window.isKeyWindow, event.window === window,
                      !(window.firstResponder is NSTextView),
                      self.visibleRect.contains(self.convert(window.mouseLocationOutsideOfEventStream, from: nil)) else { return event }
                let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option, .function])
                let space = event.charactersIgnoringModifiers == " " && modifiers.isEmpty
                let commandY = event.charactersIgnoringModifiers == "y" && modifiers == .command
                guard space || commandY else { return event }
                if !event.isARepeat { self.open?() }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
