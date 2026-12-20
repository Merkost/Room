import Accessibility
import SwiftUI

struct RoomActivityPill: View {
    private static let markSize: CGFloat = 14
    private static let height: CGFloat = 28
    var stop: (RoomActivityPillState.Tool) -> Void = { _ in }
    var restore: (UUID) -> Void = { _ in }
    var showHistory: () -> Void = {}
    /// The window's own bar: nothing while idle, and "Working" in place of a path while a scan runs.
    var prefersQuietIdleLabel = false

    @Environment(\.roomActivityCenter) private var center
    @Environment(\.roomMotion) private var motion
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    private var hidden: Bool { hide.masksNow }
    @State private var expanded = false
    @State private var hovered = false

    private enum Mark: Hashable {
        case idle, scanning, needsAccess, made

        init(_ state: RoomActivityPillState) {
            switch state {
            case .scanning: self = .scanning
            case .needsAccess: self = .needsAccess
            case .made: self = .made
            default: self = .idle
            }
        }
    }

    /// The window's bar has nothing to say while idle: the screens already show what was measured.
    static func isShown(_ state: RoomActivityPillState, quiet: Bool) -> Bool {
        guard quiet, case .idle = state else { return true }
        return false
    }

    var body: some View {
        if let center {
            let state = center.visible
            // Always in the bar, so a change from the hidden idle state is still announced.
            HStack(spacing: 0) {
                if Self.isShown(state, quiet: prefersQuietIdleLabel) || expanded { chip(center, state) }
            }
            .onChange(of: state) { previous, next in
                if case .scanning = previous, case .scanning = next { return }
                guard next.priority > 0 else { return }
                AccessibilityNotification.Announcement(spoken(next)).post()
            }
        }
    }

    private func chip(_ center: RoomActivityCenter, _ state: RoomActivityPillState) -> some View {
        let appearance = Mark(state)
        let text = toolbarLabel(state)
        return Button {
            expanded.toggle()
        } label: {
            HStack(spacing: 7) {
                dot(appearance)
                RoomChangingLabel(value: text, animates: !hidden) {
                    Text(text).font(RoomTokens.Screen2.chipFont)
                        .foregroundStyle(RoomTokens.Ink.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: 200)
                }
            }
            .padding(.horizontal, RoomTokens.Screen2.chipPadH)
            .frame(height: Self.height + RoomTokens.Dock.barPadding * 2)
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Capsule())
        }
        .buttonStyle(RoomPressStyle())
        .roomBarSurface(Capsule(style: .circular), interactive: true)
        .accessibilityLabel(spoken(state))
        .accessibilityHint("Shows activity details")
        .onHover { inside in
            hovered = inside
            center.pause(inside || expanded)
        }
        .onChange(of: expanded) { _, open in center.pause(open || hovered) }
        .onDisappear {
            hovered = false
            center.pause(false)
        }
        .popover(isPresented: $expanded, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
                Text("Activity").font(RoomTokens.Typography.section).accessibilityHeading(.h2)
                if center.expansion.isEmpty {
                    Text(label(state)).accessibilityLabel(spoken(state))
                } else {
                    ForEach(Array(center.expansion.enumerated()), id: \.offset) { _, item in
                        HStack {
                            Text(label(item)).accessibilityLabel(spoken(item))
                            Spacer()
                            action(item)
                        }
                    }
                }
                Button("Show History") { expanded = false; showHistory() }
                    .buttonStyle(.plain)
                Button("Close") { expanded = false }
                    .keyboardShortcut(.cancelAction)
            }
            .font(RoomTokens.Typography.caption)
            .frame(minWidth: 240)
            .padding(RoomTokens.Space.group)
        }
    }

    /// The chip's dot (mockup `.chip i`): quiet at rest, the accent and a little larger while anything works.
    private func dot(_ appearance: Mark) -> some View {
        let on = appearance == .scanning || appearance == .made
        let ink = appearance == .needsAccess ? RoomTokens.Status.elevated : (on ? accent.text : RoomTokens.Ink.tertiary)
        return Circle().fill(ink)
            .frame(width: RoomTokens.Screen2.chipDot, height: RoomTokens.Screen2.chipDot)
            .scaleEffect(appearance == .scanning && motion.isFull ? 1.25 : 1)
            .animation(motion.animation(RoomTokens.Motion.check, fallback: RoomTokens.Motion.fade), value: appearance)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func mark(_ appearance: Mark) -> some View {
        if appearance == .scanning, motion.isFull {
            TimelineView(.animation) { context in
                let lap = RoomTokens.Motion.traceLap
                let elapsed = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: lap)
                markPath(phase: elapsed / lap, ink: RoomTokens.Ink.secondary)
            }
            .accessibilityHidden(true)
        } else if appearance == .made {
            RoomMadeMark(color: accent.text)
                .accessibilityHidden(true)
        } else {
            let ink = appearance == .needsAccess ? RoomTokens.Status.elevated : RoomTokens.Ink.secondary
            markPath(phase: nil, ink: ink).accessibilityHidden(true)
        }
    }

    private func markPath(phase: Double?, ink: Color) -> some View {
        // The mark's 48-unit body, y down as this view draws.
        let unit = Self.markSize / 48
        let point: RoomPocketMark.Point = { x, y in CGPoint(x: (x - 8) * unit, y: (y - 8) * unit) }
        let outline = Path(RoomPocketMark.roomPath(point))
        let tile = Path(RoomPocketMark.tilePath(point))
        return ZStack {
            outline.stroke(ink.opacity(phase == nil ? 0.75 : 0.35), lineWidth: 1)
            if let phase {
                let end = phase + RoomTokens.Motion.traceDashFraction
                outline.trim(from: phase, to: min(1, end)).stroke(accent.text, lineWidth: 1.4)
                if end > 1 {
                    outline.trim(from: 0, to: end - 1).stroke(accent.text, lineWidth: 1.4)
                }
            }
            tile.fill(ink.opacity(phase == nil ? 1 : 0.35))
        }
    }

    @ViewBuilder
    private func action(_ state: RoomActivityPillState) -> some View {
        switch state {
        case .scanning(let tool, _, _, _):
            Button("Stop") { stop(tool); expanded = false }
        case .moved(let receipt), .made(let receipt):
            if receipt.canRestore { Button("Restore") { expanded = false; restore(receipt.id) } }
        default:
            EmptyView()
        }
    }

    private func label(_ state: RoomActivityPillState) -> String { state.label(hidden: hidden) }

    private func toolbarLabel(_ state: RoomActivityPillState) -> String {
        if prefersQuietIdleLabel, case .scanning = state { return String(localized: "Working") }
        return label(state)
    }

    private func spoken(_ state: RoomActivityPillState) -> String { state.spoken(hidden: hidden) }
}

private struct RoomMadeMark: View {
    let color: Color
    @Environment(\.roomMotion) private var motion
    @State private var settled = false

    var body: some View {
        let visible = settled || !motion.isFull
        Circle().fill(color)
            .overlay {
                RoomCheckmarkPath()
                    .trim(from: 0, to: visible ? 1 : 0)
                    .stroke(RoomTokens.Surface.canvas, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .frame(width: 7, height: 5)
                    .animation(motion.animation(RoomDS.Motion.timed(.page), fallback: nil), value: visible)
            }
            .scaleEffect(visible ? 1 : 0.6)
            .animation(motion.animation(RoomTokens.Motion.success, fallback: nil), value: visible)
            .task { settled = true }
    }
}

/// What the pill says, and what VoiceOver hears. While Hide is on neither carries a figure or a place name.
extension RoomActivityPillState {
    var plainLabel: String {
        switch self {
        case .idle(let bytes):
            bytes.map { "\(RoomFormat.gb($0)) free" } ?? "Free space unavailable"
        case .scanning(_, let location, _, _):
            location.isEmpty ? "Scanning…" : location
        case .needsAccess(let folders):
            "Needs access · \(folders) \(folders == 1 ? "folder" : "folders")"
        case .moved(let receipt), .made(let receipt):
            receipt.sentence
        case .ok(let sentence), .failed(let sentence):
            sentence
        case .stopped(let measured, let count):
            "Scan stopped · \(measured) of \(count) places"
        }
    }

    func label(hidden: Bool) -> String {
        guard hidden else { return plainLabel }
        if case .scanning = self { return "Scanning · details hidden" }
        return RoomCachesVisibility.figure(plainLabel, hidden: hidden)
    }

    func spoken(hidden: Bool) -> String {
        guard hidden else { return plainLabel }
        switch self {
        case .idle: return "Free space hidden"
        case .scanning: return "Scanning. Details hidden."
        case .moved: return "Moved to Trash. Size hidden."
        case .made: return "Made room. Size hidden."
        default: return "Activity details hidden"
        }
    }
}
