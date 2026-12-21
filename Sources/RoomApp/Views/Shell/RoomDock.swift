import AppKit
import SwiftUI

/// The window's navigation, in two floating pieces: five places as icons, the open one with its name, and beside them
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
    /// A review or Go to is open over the window: the dock's keys wait, so they never move the screen behind it.
    @Environment(\.roomBehindSheet) private var behindSheet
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
            .roomBarSurface(Capsule(style: .circular))
            slot
        }
        .fixedSize()
        .focusable()
        .focusEffectDisabled()
        .focused($dockFocused)
        .onAppear { if focusedPlace == nil { dockFocused = true } }
        .onKeyPress(.leftArrow) {
            guard !behindSheet else { return .ignored }
            step(-1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard !behindSheet else { return .ignored }
            step(1)
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "kKhH"), phases: .down) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            // Hide stays one key away behind a review: that is when a screen is most likely to be shared.
            if press.characters.lowercased() == "k" {
                guard !behindSheet else { return .ignored }
                openGoTo(true)
            } else {
                RoomHideControl.shared.toggle()
            }
            return .handled
        }
        .onKeyPress(characters: .decimalDigits, phases: .down) { press in
            guard !behindSheet, press.modifiers.isEmpty, let number = Int(press.characters),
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
            HStack(spacing: RoomTokens.Space.tight) {
                icon(place, selected: selected, row: row)
                if selected {
                    Text(title)
                        .font(RoomTokens.Dock.title)
                        .foregroundStyle(accent.text)
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.opacity)
                }
            }
            .offset(y: raised && !selected && motion.isFull ? -RoomTokens.Dock.hoverLift : 0)
            .frame(width: itemWidth(selected), height: RoomTokens.Dock.itemHeight)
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
        .accessibilityActions {
            if row.isWorking, Self.canStop(place) { Button("Stop") { stop(place) } }
        }
        .accessibilityHint(Text(verbatim: "Command \(RoomPlacePlan.shortcut(place))"))
        .accessibilityIdentifier("RoomNavigation-\(place.rawValue)")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// History has no item, so the places share the open one's width and the dock stays the size it was.
    private func itemWidth(_ selected: Bool) -> CGFloat {
        if selected { return RoomTokens.Dock.openWidth }
        let isOpen = navigation.route.highlightedScreen.map(RoomPlacePlan.dock.contains) ?? false
        let spare = isOpen ? 0 : (RoomTokens.Dock.openWidth - RoomTokens.Dock.itemWidth) / CGFloat(RoomPlacePlan.dock.count)
        return RoomTokens.Dock.itemWidth + spare
    }

    /// The glyph, with a mark on its corner only while something needs a look. Holding ⌘ shows the place's number.
    private func icon(_ place: RoomDestination, selected: Bool, row: RoomRowActivity) -> some View {
        RoomPlaceTile(glyph: RoomPlacePlan.glyph(place), selected: selected, activity: row)
            .opacity(commandHeld ? 0 : 1)
            .overlay {
                if commandHeld {
                    Text(verbatim: "⌘\(RoomPlacePlan.shortcut(place))").font(RoomTokens.Dock.title)
                        .foregroundStyle(selected ? accent.text : RoomTokens.Ink.secondary).fixedSize()
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !commandHeld, row.phase == .failed || place == .overview && belowGoal {
                    Circle().fill(RoomTokens.Status.elevated)
                        .frame(width: RoomTokens.Dock.mark, height: RoomTokens.Dock.mark)
                        .accessibilityHidden(true)
                }
            }
    }

    private func masksCount(_ place: RoomDestination) -> Bool { place == .overview && hide.masksNow }

    private func peek(_ place: RoomDestination) -> some View {
        let sentence = RoomPlacePeek.sentence(place, values, belowGoal: place == .overview && belowGoal, hide: hide) {
            RoomHideMask.display(RoomFormat.gb($0), kind: .figure, hide: hide)
        }
        return HStack(spacing: RoomTokens.Space.row) {
            Text(verbatim: RoomPlacePlan.title(place)).foregroundStyle(RoomTokens.Ink.graphite)
            Text(verbatim: sentence).foregroundStyle(RoomTokens.Ink.secondary)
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
            if let main = actions?.main { mainButton(main.displayed(for: hide), width: width).transition(.opacity) }
        }
        .frame(width: RoomTokens.Dock.slotWidth, height: RoomTokens.Dock.actionHeight, alignment: .trailing)
        .animation(motion.animation(RoomTokens.Motion.ui, fallback: RoomTokens.Motion.fade), value: actions)
        .transaction(value: hide.masksNow) { transaction in
            if hide.masksNow {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }

    private func mainButton(_ action: RoomDockAction, width: CGFloat) -> some View {
        RoomDockButton(action: action, width: width, showsShortcut: commandHeld)
            .focused($focusedAction, equals: .main)
            .overlay { if focusedAction == .main { Capsule(style: .circular).strokeBorder(RoomTokens.Ink.graphite, lineWidth: 2).padding(-3) } }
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
