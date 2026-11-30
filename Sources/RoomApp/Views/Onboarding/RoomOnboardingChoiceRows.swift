import SwiftUI

/// Step 3's three choices, one row each, read top to bottom: what it is, then what happens. Map my home folder is the
/// one filled row and the default action (Return); Check caches and Watch memory are quiet.
struct RoomOnboardingChoiceRows: View {
    let needsPicker: Bool
    let edition: RoomOnboardingEdition
    let enabled: Bool
    let focus: FocusState<RoomOnboardingChoice?>.Binding
    /// Tighter rows, for when something sits under them.
    var compact = false
    let choose: (RoomOnboardingChoice) -> Void

    @Environment(\.roomAccent) private var accent
    @State private var hovered: RoomOnboardingChoice?

    private typealias Onboarding = RoomTokens.Onboarding

    var body: some View {
        VStack(spacing: compact ? Onboarding.rowGapWithAsk : Onboarding.rowGap) {
            ForEach(RoomOnboardingChoice.allCases, id: \.self) { choice in
                row(choice)
            }
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : Onboarding.disabledOpacity)
    }

    private var height: CGFloat { compact ? Onboarding.rowHeightWithAsk : Onboarding.rowHeight }

    @ViewBuilder private func row(_ choice: RoomOnboardingChoice) -> some View {
        let filled = RoomOnboardingFlow.isProminent(choice)
        let button = Button { choose(choice) } label: {
            HStack(spacing: RoomTokens.Space.group) {
                Image(systemName: Self.glyph(choice))
                    .font(Onboarding.rowGlyph)
                    .frame(width: Onboarding.rowIcon, height: Onboarding.rowIcon)
                    .background(filled ? Color.white.opacity(Onboarding.rowIconOpacity) : RoomTokens.Surface.tile,
                                in: RoundedRectangle(cornerRadius: Onboarding.rowIconRadius, style: .continuous))
                VStack(alignment: .leading, spacing: Onboarding.rowTitleGap) {
                    Text(title(choice)).font(Onboarding.rowTitle)
                    Text(detail(choice))
                        .font(Onboarding.rowDetail)
                        .foregroundStyle(filled ? Color.white : RoomTokens.Ink.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.right")
                    .font(Onboarding.rowTitle)
                    .opacity(filled || hovered == choice ? 1 : Onboarding.rowArrowOpacity)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Onboarding.rowInset)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
        }
        .buttonStyle(RoomOnboardingRowStyle(filled: filled, accent: accent, hovered: hovered == choice,
                                            focused: focus.wrappedValue == choice))
        .focused(focus, equals: choice)
        .onHover { inside in
            if inside { hovered = choice } else if hovered == choice { hovered = nil }
        }
        .accessibilityLabel(title(choice))
        .accessibilityHint(hint(choice))
        .accessibilityIdentifier(Self.identifier(choice))
        if filled {
            button.keyboardShortcut(.defaultAction)
        } else {
            button
        }
    }

    private func title(_ choice: RoomOnboardingChoice) -> String {
        switch choice {
        case .mapHome: RoomOnboardingCopy.mapTitle(needsPicker: needsPicker)
        case .checkCaches: RoomOnboardingCopy.cachesTitle(edition: edition)
        case .menuBar: RoomOnboardingCopy.menuBarTitle
        }
    }

    private func detail(_ choice: RoomOnboardingChoice) -> String {
        switch choice {
        case .mapHome: RoomOnboardingCopy.mapContext(edition: edition, needsPicker: needsPicker)
        case .checkCaches: RoomOnboardingCopy.cachesDetail(edition: edition)
        case .menuBar: RoomOnboardingCopy.menuBarDetail
        }
    }

    private func hint(_ choice: RoomOnboardingChoice) -> String {
        switch choice {
        case .mapHome: detail(choice)
        case .checkCaches: "\(detail(choice)) \(RoomOnboardingCopy.cachesHint(edition: edition))"
        case .menuBar: "\(detail(choice)) \(RoomOnboardingCopy.menuBarHint)"
        }
    }

    private static func glyph(_ choice: RoomOnboardingChoice) -> String {
        switch choice {
        case .mapHome: "house"
        case .checkCaches: "archivebox"
        case .menuBar: "memorychip"
        }
    }

    private static func identifier(_ choice: RoomOnboardingChoice) -> String {
        switch choice {
        case .mapHome: "RoomOnboardingMapHome"
        case .checkCaches: "RoomOnboardingCheckCaches"
        case .menuBar: "RoomOnboardingMenuBar"
        }
    }
}

/// A row: filled in the accent (the screen's one filled control) or quiet on the group surface.
/// Hover lifts a little, a press squashes; Reduce Motion keeps only the colour change.
private struct RoomOnboardingRowStyle: ButtonStyle {
    let filled: Bool
    let accent: RoomTokens.Accent
    let hovered: Bool
    let focused: Bool

    @Environment(\.roomMotion) private var motion
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: RoomTokens.Radius.group, style: .continuous)
        let pressed = configuration.isPressed
        let scale: CGFloat = pressed ? RoomTokens.Onboarding.rowPress : (hovered ? RoomTokens.Onboarding.rowHover : 1)
        return configuration.label
            .foregroundStyle(filled ? Color.white : RoomTokens.Ink.graphite)
            .background {
                ZStack {
                    shape.fill(filled ? accent.fill : RoomTokens.Surface.group)
                    if !filled, hovered { shape.fill(accent.wash) }
                }
            }
            .overlay {
                shape.strokeBorder(filled ? Color.clear : (hovered ? accent.text : outline),
                                   lineWidth: hovered || contrast == .increased ? 1.5 : 1)
            }
            .overlay {
                if focused {
                    shape.inset(by: -4).strokeBorder(accent.text.opacity(0.7), lineWidth: 2)
                }
            }
            .contentShape(shape)
            .scaleEffect(motion.isFull ? scale : 1)
            .opacity(pressed && !motion.isFull ? 0.7 : 1)
            .animation(motion.isFull ? (pressed ? RoomTokens.Motion.quick : RoomTokens.Motion.bounce) : nil, value: pressed)
            .animation(motion.animation(RoomTokens.Motion.swell), value: hovered)
    }

    private var outline: Color {
        contrast == .increased ? RoomTokens.Ink.secondary : RoomTokens.Surface.line
    }
}
