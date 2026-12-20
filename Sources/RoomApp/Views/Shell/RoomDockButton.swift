import SwiftUI

/// The dock's main button. One button that changes as the work does: Scan, then Stop with a ring that fills as parts
/// are counted, then Review with what would go. Its round end says what pressing it does.
struct RoomDockButton: View {
    let action: RoomDockAction
    let width: CGFloat
    /// ⌘ is down: the round end shows the button's shortcut, as the places show theirs.
    var showsShortcut = false

    @Environment(\.roomAccent) private var accent
    @Environment(\.roomMotion) private var motion
    @Environment(\.roomBehindSheet) private var behindSheet
    @State private var hovering = false

    private var live: Bool { action.enabled && !action.waiting }
    private var lit: Bool { hovering && live }

    var body: some View {
        Button(action: action.perform) {
            HStack(spacing: RoomTokens.Space.inner) {
                label.frame(maxWidth: .infinity)
                if !action.waiting {
                    end.frame(width: RoomTokens.Dock.well, height: RoomTokens.Dock.well)
                        .transition(.opacity)
                }
            }
            .padding(.leading, RoomTokens.Dock.mainInset)
            .padding(.trailing, action.waiting ? RoomTokens.Dock.mainInset : RoomTokens.Dock.wellInset)
            .frame(width: width, height: RoomTokens.Dock.actionHeight)
            .background { surface }
            .contentShape(Capsule(style: .circular))
        }
        .buttonStyle(RoomPressStyle())
        .keyboardShortcut(behindSheet ? nil : KeyboardShortcut(.return, modifiers: .command))
        .disabled(!live)
        .onHover { inside in
            withAnimation(motion.animation(RoomTokens.Motion.hover, fallback: RoomTokens.Motion.fade)) { hovering = inside }
        }
        .help(action.hint ?? action.spoken)
        .accessibilityLabel(action.spoken)
        .accessibilityHint(action.hint ?? "")
        // Seen as the ring: the screen's supporting line already says the count.
        .accessibilityValue(action.progress?.words ?? "")
        .accessibilityIdentifier(action.identifier)
    }

    private var label: some View {
        HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.tight) {
            Text(action.title).font(RoomTokens.Dock.mainFont).contentTransition(.opacity)
            if let figure = action.figure {
                Text(figure).font(RoomTokens.Dock.mainFigure).contentTransition(.numericText())
                    .transition(.identity)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .foregroundStyle(ink)
    }

    private var ink: Color {
        guard live else { return RoomTokens.Ink.secondary }
        return action.filled ? .white : RoomTokens.Ink.graphite
    }

    // MARK: The round end

    private var end: some View {
        ZStack {
            if action.stops {
                RoomCountRing(fraction: action.progress?.fraction, color: accent.text, lineWidth: RoomTokens.Dock.wellStroke)
            } else {
                Circle().fill(endFill)
            }
            if showsShortcut, live {
                Text(verbatim: "⌘↩").font(RoomTokens.Dock.title).foregroundStyle(endInk).fixedSize()
            } else if action.stops {
                RoundedRectangle(cornerRadius: RoomTokens.Dock.wellStopRadius, style: .continuous)
                    .fill(RoomTokens.Ink.graphite)
                    .frame(width: RoomTokens.Dock.wellStop, height: RoomTokens.Dock.wellStop)
            } else {
                RoomChangingSymbol(name: action.symbol ?? "arrow.right", color: endInk)
                    .font(RoomTokens.Dock.wellSymbol)
                    .offset(x: lit && action.symbol == nil && motion.isFull ? RoomTokens.Dock.wellLean : 0)
            }
        }
        .accessibilityHidden(true)
    }

    private var endFill: Color {
        guard action.filled, live else { return RoomTokens.Surface.track }
        return .white.opacity(lit ? 1 : RoomTokens.Dock.wellFill)
    }

    private var endInk: Color {
        guard live else { return RoomTokens.Ink.tertiary }
        return action.filled ? (lit ? accent.fill : .white) : RoomTokens.Ink.graphite
    }

    // MARK: The surface

    @ViewBuilder private var surface: some View {
        if action.waiting {
            Capsule(style: .circular).strokeBorder(RoomTokens.Surface.line2,
                                   style: StrokeStyle(lineWidth: 1, dash: RoomTokens.Dock.waitingDash))
                .transition(.opacity)
        } else if action.filled {
            Color.clear.roomDockFill(accent, enabled: live) // one-filled: the dock's, the window's only filled button
                .transition(.opacity)
        } else {
            Color.clear.roomBarSurface(Capsule(style: .circular), interactive: live)
                .transition(.opacity)
        }
    }
}

extension EnvironmentValues {
    /// A review or Go to is open over this view, so its keyboard shortcuts wait.
    @Entry var roomBehindSheet = false
}
