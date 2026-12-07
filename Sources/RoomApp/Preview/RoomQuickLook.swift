import AppKit
import QuickLook
import SwiftUI

nonisolated struct RoomQuickLookAction: Equatable {
    let rowID: UUID
    let target: RoomPreviewTarget
    let request: @MainActor () -> Void
    let update: @MainActor (RoomPreviewTarget.File?, Bool) -> Void

    @MainActor func open(wantsPreview: Bool = true, whileCurrent: () -> Bool = { true }) async -> Bool {
        guard whileCurrent() else { return false }
        let file = await target.openIfEligible()
        guard !Task.isCancelled, whileCurrent() else { return false }
        update(file, wantsPreview)
        return file != nil
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rowID == rhs.rowID && lhs.target == rhs.target
    }
}

extension FocusedValues {
    @Entry var roomQuickLookAction: RoomQuickLookAction?
}

nonisolated struct RoomPreviewScan: Equatable {
    var caches: Date?
    var disk: Date?
}

nonisolated enum RoomPreviewFileState: Equatable {
    case local(RoomPreviewEligibility.FileVersion)
    case unavailable
}

extension EnvironmentValues {
    @Entry var roomPreviewScan = RoomPreviewScan()
    @Entry var roomPreviewFileState: RoomPreviewFileState?
}

extension View {
    func roomQuickLook(_ url: URL?) -> some View {
        roomQuickLook(url) { EmptyView() }
    }

    func roomQuickLook<Menu: View>(_ url: URL?, focusRow: Bool = false, focusedRow: (() -> Bool)? = nil,
                                   @ViewBuilder menu: () -> Menu) -> some View {
        modifier(RoomQuickLook(url: url, focusRow: focusRow, focusedRow: focusedRow, menu: menu()))
    }
}

private struct RoomQuickLook<Menu: View>: ViewModifier {
    let url: URL?
    let focusRow: Bool
    /// A composite row supplies the focus of its main control.
    let focusedRow: (() -> Bool)?
    let menu: Menu
    @Environment(\.roomHide) private var hide
    @Environment(\.roomBehindSheet) private var behindSheet
    @Environment(\.roomPreviewScan) private var scan
    @FocusState private var rowFocused: Bool
    @State private var rowID = UUID()
    @State private var checked: Snapshot?
    @State private var pending: UUID?
    @State private var preview: RoomPreviewAccess?
    @State private var hovering = false
    @State private var visible = false

    private struct Refresh: Equatable {
        let target: RoomPreviewTarget?
        let scan: RoomPreviewScan
        let watch: Bool
    }

    private struct Snapshot: Equatable {
        let target: RoomPreviewTarget
        let scan: RoomPreviewScan
        let fileState: RoomPreviewFileState
    }

    private struct Opening: Equatable {
        let target: RoomPreviewTarget?
        let id: UUID?
    }

    func body(content: Content) -> some View {
        let target = url?.hasDirectoryPath == true ? nil : RoomPreviewTarget(url: url, hide: hide)
        let activeTarget = behindSheet ? nil : target
        let focused = focusedRow?() ?? rowFocused
        let watch = visible || focused || hovering
        let fileState = activeTarget == checked?.target && scan == checked?.scan ? checked?.fileState : nil
        let available = fileState != nil && fileState != .unavailable
        let action = target.map { target in
            RoomQuickLookAction(rowID: rowID, target: target, request: { pending = UUID() }) { file, wantsPreview in
                let fileState: RoomPreviewFileState = file.map { .local($0.version) } ?? .unavailable
                let snapshot = Snapshot(target: target, scan: scan, fileState: fileState)
                if checked != snapshot { checked = snapshot }
                if wantsPreview, let file { preview = file.access }
            }
        }
        return row(content, canFocus: activeTarget != nil && (available || rowFocused))
            .environment(\.roomPreviewFileState, fileState)
            .focusedValue(\.roomQuickLookAction, focused && available ? action : nil)
            .onHover { hovering = $0 }
            .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
            .background {
                if let action {
                    RoomQuickLookRow(action: action, focused: focusedRow ?? { $rowFocused.wrappedValue },
                                     behindSheet: behindSheet, hovering: hovering)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .contextMenu {
                if available, let action { Button("Quick Look", action: action.request) }
                menu
            }
            .accessibilityActions {
                if available, let action { Button("Quick Look", action: action.request) }
            }
            .quickLookPreview(Binding(get: { activeTarget == nil ? nil : preview?.url },
                                      set: { if $0 == nil { preview = nil } }))
            .task(id: Refresh(target: activeTarget, scan: scan, watch: watch)) {
                guard let action, activeTarget != nil else { return }
                // A scan refreshes mounted rows. Keep watching the ones someone can see or interact with.
                repeat {
                    _ = await action.open(wantsPreview: false)
                    guard watch else { return }
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                } while !Task.isCancelled
            }
            .task(id: Opening(target: activeTarget, id: pending)) {
                guard pending != nil, let action, activeTarget != nil else { return }
                _ = await action.open { !RoomHideControl.shared.state.isOn }
                if !Task.isCancelled { pending = nil }
            }
            .onChange(of: activeTarget) { _, _ in
                pending = nil
                preview = nil
            }
            .onDisappear {
                pending = nil
                preview = nil
            }
    }

    @ViewBuilder private func row(_ content: Content, canFocus: Bool) -> some View {
        if focusRow {
            content.focusable(canFocus).focused($rowFocused)
        } else if focusedRow != nil {
            content
        } else {
            content.focused($rowFocused)
        }
    }
}

nonisolated struct RoomQuickLookRoute<Row> {
    let row: Row
    let focused: Bool
    let pointed: Bool
    let behindSheet: Bool

    init(_ row: Row, focused: Bool = false, pointed: Bool = false, behindSheet: Bool = false) {
        self.row = row
        self.focused = focused
        self.pointed = pointed
        self.behindSheet = behindSheet
    }

    static func candidates(in frontToBack: [Self], focusIsFree: Bool) -> [Row] {
        let rows = frontToBack.filter { !$0.behindSheet }
        if let focused = rows.first(where: \.focused) { return [focused.row] }
        return focusIsFree ? rows.filter(\.pointed).map(\.row) : []
    }
}

private struct RoomQuickLookRow: NSViewRepresentable {
    let action: RoomQuickLookAction
    let focused: () -> Bool
    let behindSheet: Bool
    let hovering: Bool

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.row = self
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) {
        view.row = nil
    }

    final class Anchor: NSView {
        var row: RoomQuickLookRow?
    }
}

/// Route both shortcuts once, before AppKit would dispatch Space or the History key equivalent.
final class RoomQuickLookKeys {
    private var monitor: Any?
    private var forwarding = false
    private var pending: [UInt16: Press] = [:]
    private var consumed: Set<UInt16> = []

    private final class Press {
        var trailing: [NSEvent] = []
        var task: Task<Void, Never>?
    }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            return self.route(event)
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for press in pending.values { press.task?.cancel() }
        pending.removeAll()
        consumed.removeAll()
    }

    private func route(_ event: NSEvent) -> NSEvent? {
        guard !forwarding else { return event }
        let code = event.keyCode
        if event.type == .keyUp {
            if let press = pending.removeValue(forKey: code) {
                press.trailing.append(event)
                return nil
            }
            return consumed.remove(code) == nil ? event : nil
        }
        if event.isARepeat {
            if let press = pending[code] {
                press.trailing.append(event)
                return nil
            }
            return consumed.contains(code) ? nil : event
        }
        consumed.remove(code)
        guard Self.isPreviewShortcut(event), !RoomHideControl.shared.state.isOn,
              let window = event.window ?? NSApp.keyWindow, window.isKeyWindow, window.attachedSheet == nil else { return event }
        let candidates = Self.candidates(in: window)
        guard !candidates.isEmpty else { return event }

        let responder = window.firstResponder
        let press = Press()
        pending[code] = press
        press.task = Task { [weak self, weak window, weak responder] in
            guard let self, let window else { return }
            var handled = false
            for (anchor, action) in candidates {
                handled = await action.open {
                    monitor != nil && window.isKeyWindow && window.firstResponder === responder && window.attachedSheet == nil
                        && !RoomHideControl.shared.state.isOn && anchor.window === window
                        && anchor.row?.behindSheet == false && anchor.row?.action == action
                }
                if handled { break }
            }
            if pending[code] === press {
                pending[code] = nil
                if handled { consumed.insert(code) }
            }
            if !handled, monitor != nil, window.isKeyWindow, window.firstResponder === responder, window.attachedSheet == nil {
                // Return the original press to AppKit in order if its off-main-thread eligibility check declined it.
                forwarding = true
                NSApp.sendEvent(event)
                for following in press.trailing { NSApp.sendEvent(following) }
                forwarding = false
            }
        }
        return nil
    }

    private static func isPreviewShortcut(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option, .function])
        switch event.charactersIgnoringModifiers {
        case " ": return modifiers.isEmpty
        case "y": return modifiers == .command
        default: return false
        }
    }

    private static func candidates(in window: NSWindow) -> [(RoomQuickLookRow.Anchor, RoomQuickLookAction)] {
        guard let content = window.contentView else { return [] }
        let point = window.mouseLocationOutsideOfEventStream
        let rows = frontToBack(in: content).compactMap { anchor -> RoomQuickLookRoute<RoomQuickLookRow.Anchor>? in
            guard let row = anchor.row else { return nil }
            return RoomQuickLookRoute(anchor, focused: row.focused(),
                                      pointed: row.hovering && anchor.visibleRect.contains(anchor.convert(point, from: nil)),
                                      behindSheet: row.behindSheet)
        }
        let focusIsFree = window.firstResponder == nil || window.firstResponder === window
        return RoomQuickLookRoute.candidates(in: rows, focusIsFree: focusIsFree).compactMap { anchor in
            anchor.row.map { (anchor, $0.action) }
        }
    }

    private static func frontToBack(in view: NSView) -> [RoomQuickLookRow.Anchor] {
        guard !view.isHidden else { return [] }
        if let anchor = view as? RoomQuickLookRow.Anchor { return [anchor] }
        return view.subviews.reversed().flatMap(frontToBack)
    }
}
