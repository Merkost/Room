import AppKit
import SwiftUI

/// The window's navigation, in two floating pieces: five places with their figures and engine states, and beside them
/// the open screen's next step in a fixed-width slot, so the places never move. History, Settings and Go to sit in the
/// top bar.
struct RoomDock: View {
    let navigation: RoomWindowNavigation
    var values = RoomPlaceValue.Input()
    var activity: [RoomDestination: RoomRowActivity] = [:]
    var belowGoal = false
    var actions: RoomDockActions? = nil
    var stop: (RoomDestination) -> Void = { _ in }
    var openGoTo: (_ keyboard: Bool) -> Void = { _ in }

    @Environment(\.roomMotion) private var motion
    @Environment(\.roomHide) private var hide
    @Environment(\.roomAccent) private var accent
    @State private var hoveredPlace: RoomDestination?
    @State private var commandHeld = false
    @FocusState private var focusedPlace: RoomDestination?
    /// The dock itself holds focus when no item does, so the window always has a focused view (the menu bar's screen
    /// commands read the scene's focused values) and 1 to 7, the arrows, K and H work from the first frame.
    @FocusState private var dockFocused: Bool
    @FocusState private var focusedAction: Slot?
    /// The place whose summary is showing: the one pointed at or focused, after a short rest.
    @State private var peekPlace: RoomDestination?
    @Namespace private var selection

    private enum Slot { case main, side }

    /// The places as menu items (the Go menu and its tests read titles and ⌘ numbers from here).
    static let items: [NavigationItem] = RoomPlacePlan.places.map { place in
        let menu = RoomMenuModel.Destination(rawValue: place.rawValue)
        return NavigationItem(destination: place, title: RoomPlacePlan.title(place), symbol: menu?.symbol ?? "",
                              shortcut: Character(String(RoomPlacePlan.shortcut(place))))
    }

    /// Stop exists where an engine can stop; a cleanup that is moving files has none.
    static func canStop(_ place: RoomDestination) -> Bool { [.clean, .developer, .disk].contains(place) }

    var body: some View {
        HStack(spacing: RoomTokens.Dock.pieceGap) {
            HStack(spacing: RoomTokens.Dock.itemGap) {
                ForEach(RoomPlacePlan.dock, id: \.self) { item($0) }
            }
            .padding(RoomTokens.Dock.padding)
            .roomBarSurface(RoundedRectangle(cornerRadius: RoomTokens.Dock.radius, style: .continuous))
            slot
        }
        .fixedSize()
        .focusable()
        .focusEffectDisabled()
        .focused($dockFocused)
        .onAppear { if focusedPlace == nil { dockFocused = true } }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(characters: CharacterSet(charactersIn: "kKhH"), phases: .down) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            if press.characters.lowercased() == "k" { openGoTo(true) } else { RoomHideControl.shared.toggle() }
            return .handled
        }
        .onKeyPress(characters: .decimalDigits, phases: .down) { press in
            guard press.modifiers.isEmpty, let number = Int(press.characters),
                  let target = RoomPlacePlan.place(forShortcut: number) else { return .ignored }
            select(target, origin: .keyboard)
            focus(target)
            return .handled
        }
        .onModifierKeysChanged(mask: .command, initial: true) { _, keys in commandHeld = keys.contains(.command) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            commandHeld = false
        }
        .task(id: hoveredPlace ?? focusedPlace) {
            let target = hoveredPlace ?? focusedPlace
            // Moving along an open peek follows at once; the first one waits, so crossing the dock stays calm.
            if peekPlace != nil, target != nil { peekPlace = target; return }
            peekPlace = nil
            guard target != nil else { return }
            do { try await Task.sleep(for: RoomTokens.Dock.peekDelay) } catch { return }
            withAnimation(motion.animation(RoomTokens.Motion.hover, fallback: RoomTokens.Motion.fade)) { peekPlace = target }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Room places")
    }

    // MARK: Places

    private func item(_ place: RoomDestination) -> some View {
        let selected = navigation.route.highlightedScreen == place
        let value = RoomPlaceValue.make(place, values)
        let title = RoomPlacePlan.title(place)
        let row = activity[place] ?? RoomRowActivity()
        let raised = hoveredPlace == place || focusedPlace == place
        let shape = RoundedRectangle(cornerRadius: RoomTokens.Dock.itemRadius, style: .continuous)
        return Button {
            select(place, origin: RoomSelectionOrigin.controlActivation)
        } label: {
            VStack(spacing: 1) {
                RoomPlaceTile(glyph: RoomPlacePlan.glyph(place), selected: selected, activity: row)
                Text(title)
                    .font(selected ? RoomTokens.Dock.titleSelected : RoomTokens.Dock.title)
                    .foregroundStyle(selected ? accent.text : RoomTokens.Ink.graphite)
                    .lineLimit(1)
                figure(place, value: value, row: row)
                    .frame(height: RoomTokens.Dock.figureHeight)
                    // A finished scan bumps its figure once.
                    .phaseAnimator([false, true, false], trigger: row.finishedAt) { figure, bumped in
                        figure.scaleEffect(bumped && row.finishedAt != nil && motion.isFull ? 1.25 : 1)
                    } animation: { _ in RoomTokens.Motion.check }
            }
            .offset(y: raised && !selected && motion.isFull ? -RoomTokens.Dock.hoverLift : 0)
            .frame(width: RoomTokens.Dock.itemWidth, height: RoomTokens.Dock.itemHeight)
            .background {
                // One shape marks the open place; nothing else in the item has a background.
                if selected {
                    shape.fill(accent.wash)
                        .matchedGeometryEffect(id: "dock-selection", in: selection)
                }
            }
            .overlay { if focusedPlace == place { shape.strokeBorder(accent.text, lineWidth: 2) } }
            .contentShape(shape)
        }
        .buttonStyle(RoomHoverButtonStyle(cornerRadius: RoomTokens.Dock.itemRadius, showsFeedback: !selected))
        .focused($focusedPlace, equals: place)
        .onKeyPress(.return) { select(place, origin: .keyboard); return .handled }
        .onKeyPress(.space) { select(place, origin: .keyboard); return .handled }
        .overlay(alignment: .bottom) {
            if raised && row.showsSentence || peekPlace == place {
                Group {
                    if row.showsSentence { bubble(place, row: row) } else { peek(place) }
                }
                    // The gap above the item takes the pointer too, so it can travel up to Stop without losing it.
                    .padding(.bottom, RoomTokens.Dock.padding)
                    .contentShape(Rectangle())
                    .padding(.bottom, RoomTokens.Dock.itemHeight)
                    .transition(.opacity)
            }
        }
        .onHover { inside in
            withAnimation(motion.animation(RoomTokens.Motion.hover, fallback: RoomTokens.Motion.fade)) {
                if inside { hoveredPlace = place } else if hoveredPlace == place { hoveredPlace = nil }
            }
        }
        .accessibilityLabel(title)
        .accessibilityValue(Self.spokenValue(value, activity: row, hidden: hide.masksNow)
            + (place == .overview && belowGoal ? ", under your goal" : ""))
        .accessibilityAction(named: "Stop") { if row.isWorking, Self.canStop(place) { stop(place) } }
        .accessibilityHint(Text(verbatim: "Command \(RoomPlacePlan.shortcut(place))"))
        .accessibilityIdentifier("RoomNavigation-\(place.rawValue)")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    @ViewBuilder private func figure(_ place: RoomDestination, value: RoomPlaceValue, row: RoomRowActivity) -> some View {
        if commandHeld {
            caption("⌘\(RoomPlacePlan.shortcut(place))")
        } else if row.isWorking {
            // Overview counts gigabytes while it makes room, so Hide covers its count.
            caption(masksCount(place) ? "…" : row.of.map { "\(row.done)/\($0)" } ?? "…")
        } else if row.phase == .failed {
            Image(systemName: "exclamationmark.circle.fill")
                .font(RoomTokens.Typography.micro)
                .foregroundStyle(RoomTokens.Status.elevated)
        } else if place == .overview, belowGoal, case .size(let text) = value {
            RoomMaskable(text).font(RoomTokens.Nav.valueUnseen).foregroundStyle(RoomTokens.Status.elevated)
        } else if value == .none {
            Capsule().fill(RoomTokens.Surface.line2)
                .frame(width: RoomTokens.Dock.noFigure.width, height: RoomTokens.Dock.noFigure.height)
                .accessibilityHidden(true)
        } else {
            // What can go is the one figure that asks for something, so it carries the accent.
            RoomPlaceValueView(value: value, emphasised: row.unseen || place == .clean && value.isSize)
                .contentTransition(.numericText())
        }
    }

    private func masksCount(_ place: RoomDestination) -> Bool { place == .overview && hide.masksNow }

    private func caption(_ text: String) -> some View {
        Text(verbatim: text).font(RoomTokens.Nav.value).foregroundStyle(RoomTokens.Ink.tertiary)
            .contentTransition(.numericText()).accessibilityHidden(true)
    }

    private func peek(_ place: RoomDestination) -> some View {
        let sentence = RoomPlacePeek.sentence(place, values, belowGoal: place == .overview && belowGoal, hide: hide) {
            RoomHideMask.display(RoomFormat.gb($0), kind: .figure, hide: hide)
        }
        return HStack(spacing: RoomTokens.Space.row) {
            Text(verbatim: sentence).foregroundStyle(RoomTokens.Ink.graphite)
            Text(verbatim: "⌘\(RoomPlacePlan.shortcut(place))").foregroundStyle(RoomTokens.Ink.tertiary)
        }
        .font(RoomTokens.Nav.sentence)
        .padding(.horizontal, RoomTokens.Space.row)
        .padding(.vertical, RoomTokens.Space.inner)
        .modifier(DockBubble())
        .accessibilityHidden(true)
    }

    /// What the place's engine is doing, with Stop where it can stop.
    private func bubble(_ place: RoomDestination, row: RoomRowActivity) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            RoomMaskable(row.sentence)
                .font(RoomTokens.Nav.sentence)
                .foregroundStyle(row.showsCheck ? accent.text : RoomTokens.Ink.graphite)
            if let dots = row.dots, !masksCount(place) { RoomCountedDots(total: dots.total, filled: dots.filled) }
            if row.isWorking, Self.canStop(place) {
                Button("Stop") { stop(place) }
                    .roomLink(accent)
                    .font(RoomTokens.Nav.value.weight(.medium))
                    .accessibilityLabel("Stop \(RoomPlacePlan.title(place))")
            }
        }
        .padding(.horizontal, RoomTokens.Space.row)
        .padding(.vertical, RoomTokens.Space.inner)
        .modifier(DockBubble())
    }

    // MARK: The action slot

    /// Fixed width, so the places never shift as the screen's next step changes. The button fills the slot and makes
    /// room for the round second action when there is one.
    private var slot: some View {
        let side = actions?.side
        let width = RoomTokens.Dock.slotWidth
            - (side == nil ? 0 : RoomTokens.Dock.sideSize + RoomTokens.Dock.sideGap)
        return HStack(spacing: RoomTokens.Dock.sideGap) {
            if let side { sideButton(side).transition(.opacity) }
            if let main = actions?.main { mainButton(main, width: width).transition(.opacity) }
        }
        .frame(width: RoomTokens.Dock.slotWidth, height: RoomTokens.Dock.actionHeight, alignment: .trailing)
        .animation(motion.animation(RoomTokens.Motion.ui, fallback: RoomTokens.Motion.fade), value: actions)
    }

    @ViewBuilder private func mainButton(_ action: RoomDockAction, width: CGFloat) -> some View {
        let button = Button(action: action.perform) {
            HStack(spacing: RoomTokens.Space.inner) {
                if let symbol = action.symbol { RoomChangingSymbol(name: symbol, color: mainInk(action)) }
                Text(action.title).contentTransition(.numericText())
            }
            .font(RoomTokens.Dock.mainFont)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(width: width - RoomTokens.Dock.mainInset * 2, height: RoomTokens.Dock.actionHeight)
            // The filled style pads its own label; the quiet one pads here so the whole capsule takes the click.
            .padding(.horizontal, action.filled ? 0 : RoomTokens.Dock.mainInset)
            .contentShape(Capsule())
        }
        .disabled(!action.enabled)
        .help(action.hint ?? action.title)
        .accessibilityHint(action.hint ?? "")
        // Seen as the fill: the screen's supporting line already shows the count.
        .accessibilityValue(action.progress?.words ?? "")
        .accessibilityIdentifier(action.identifier)
        Group {
            if action.filled {
                button.roomScreenPrimary(accent) // one-filled: the dock's, the window's only filled button
                    .shadow(color: RoomTokens.Surface.panelShadow, radius: RoomTokens.Nav.shadowRadius,
                            y: RoomTokens.Nav.shadowY)
            } else {
                button.buttonStyle(RoomPressStyle())
                    .foregroundStyle(action.enabled ? RoomTokens.Ink.graphite : RoomTokens.Ink.tertiary)
                    .roomBarSurface(Capsule(), interactive: action.enabled)
            }
        }
        // The button fills as parts are counted; work that is not counted is never drawn as progress.
        .overlay {
            if let fraction = action.progress?.fraction {
                GeometryReader { geometry in
                    Rectangle().fill(accent.wash)
                        .frame(width: geometry.size.width * fraction)
                        .animation(motion.animation(RoomTokens.Motion.ring, fallback: nil), value: fraction)
                }
                .clipShape(Capsule())
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .focused($focusedAction, equals: .main)
        .overlay { if focusedAction == .main { Capsule().strokeBorder(RoomTokens.Ink.graphite, lineWidth: 2).padding(-3) } }
    }

    private func mainInk(_ action: RoomDockAction) -> Color {
        guard action.enabled else { return action.filled ? RoomTokens.Ink.secondary : RoomTokens.Ink.tertiary }
        return action.filled ? .white : RoomTokens.Ink.graphite
    }

    private func sideButton(_ action: RoomDockAction) -> some View {
        Button(action: action.perform) {
            Image(systemName: action.symbol ?? "arrow.clockwise")
                .font(RoomTokens.Dock.mainFont)
                .frame(width: RoomTokens.Dock.sideSize, height: RoomTokens.Dock.sideSize)
                .contentShape(Circle())
        }
        .buttonStyle(RoomPressStyle())
        .roomBarSurface(Circle(), interactive: action.enabled)
        .focused($focusedAction, equals: .side)
        .overlay { if focusedAction == .side { Circle().strokeBorder(accent.text, lineWidth: 2) } }
        .foregroundStyle(action.enabled ? RoomTokens.Ink.graphite : RoomTokens.Ink.tertiary)
        .disabled(!action.enabled)
        .help(action.title)
        .accessibilityLabel(action.title)
        .accessibilityIdentifier(action.identifier)
    }

    // MARK: Moving

    static func spokenValue(_ value: RoomPlaceValue, activity: RoomRowActivity = RoomRowActivity(),
                            hidden: Bool = false) -> String {
        var parts: [String] = []
        switch value {
        case .none: break
        case .size(let text): parts.append(hidden ? "size hidden" : text)
        case .words(let text): parts.append(text)
        }
        if activity.showsSentence { parts.append(hidden ? "working" : activity.sentence) }
        if activity.unseen { parts.append("new result") }
        return parts.joined(separator: ", ")
    }

    /// Pointer selection slides the pill on the 260 ms critically damped spring. Keyboard and programmatic selection
    /// jump, and Reduce Motion drops the travel.
    static func selectionAnimation(origin: RoomSelectionOrigin, motion: RoomMotionPolicy) -> Animation? {
        origin == .pointer ? motion.animation(RoomTokens.Motion.ui, fallback: nil) : nil
    }

    private func select(_ place: RoomDestination, origin: RoomSelectionOrigin) {
        let route = RoomRoute.screen(place)
        if let animation = Self.selectionAnimation(origin: origin, motion: motion) {
            withAnimation(animation) { navigation.select(route, origin: origin) }
        } else {
            navigation.select(route, origin: origin)
        }
    }

    private func step(_ offset: Int) {
        // From the open screen, not the focused item: History and Settings have no item to hold focus.
        let target = RoomPlacePlan.step(from: navigation.route.highlightedScreen ?? .disk, by: offset)
        select(target, origin: .keyboard)
        focus(target)
    }

    private func focus(_ place: RoomDestination) {
        if RoomPlacePlan.dock.contains(place) {
            focusedPlace = place
        } else {
            focusedPlace = nil
            dockFocused = true
        }
    }
}

/// The small panel above a dock item.
private struct DockBubble: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: RoomTokens.Nav.peekRadius, style: .continuous)
        content
            .background(RoomTokens.Surface.toastGlass, in: shape)
            .overlay(shape.strokeBorder(RoomTokens.Surface.line, lineWidth: 0.5))
            .shadow(color: RoomTokens.Surface.panelShadow, radius: 14, y: 8)
            .fixedSize()
    }
}

nonisolated struct NavigationItem: Identifiable, Sendable {
    let destination: RoomDestination
    let title: String
    let symbol: String
    let shortcut: Character?
    var id: String { destination.rawValue }
    var help: String { shortcut.map { "\(title) (⌘\($0))" } ?? title }
}
