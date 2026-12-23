#if !ROOM_APP_STORE
import AppKit
import RoomCore
import SwiftUI

/// Clean Up's list, or one card in its place. The list stays mounted underneath, so it is found as it was left.
struct RoomOneByOneColumn<Rows: View>: View {
    let cleanUp: RoomCleanUpModel
    let cache: RoomViewModel
    let developer: RoomDeveloperModel
    let insights: RoomInsightsModel
    let keeps: RoomSortStore
    let items: [RoomCleanUpItem]
    /// A sheet is in front.
    let covered: Bool
    let isFinding: Bool
    /// The list as it is now, for what happens between two redraws.
    let rows: () -> [RoomCleanUpItem]
    let toggle: (RoomCleanUpItem) -> Void
    /// Takes the link for the heading, or nil where there is nothing to go through.
    @ViewBuilder let list: (AnyView?) -> Rows

    @Environment(\.roomAccent) private var accent
    @Environment(\.roomBehindSheet) private var behindSheet
    @State private var cards: RoomOneByOneModel?
    @FocusState private var linkFocused: Bool
    @AccessibilityFocusState private var linkHeard: Bool

    private var canOpen: Bool {
        cache.canEditSelection && !cache.isAfterRestore && !RoomCleanUpModel.cards(items).isEmpty
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            list(canOpen ? AnyView(link) : nil)
                // Rows nobody can see don't answer Space either.
                .environment(\.roomBehindSheet, behindSheet || cards != nil)
                .opacity(cards == nil ? 1 : 0)
                .allowsHitTesting(cards == nil)
                .disabled(cards != nil)
                .accessibilityHidden(cards != nil)
            if let cards {
                RoomOneByOneView(model: cards, home: insights.suggestedHome, enabled: cache.canEditSelection,
                                 covered: covered, close: close)
                    .transition(.opacity)
            }
        }
        .onChange(of: cleanUp.oneByOneRequested && !isFinding && !covered, initial: true) { _, ready in
            if ready, cleanUp.takeOneByOneRequest() { open() }
        }
        .onChange(of: cards == nil ? [] : items.filter { $0.part == .untouched }) { _, rows in cards?.listChanged(rows) }
        .onChange(of: cards?.isFinished) { _, finished in
            guard finished == true else { return }
            Self.announce("That’s all of them.", priority: .low)
            close()
        }
        .onChange(of: cache.isScanning || cache.isAfterRestore) { _, ended in if ended { close() } }
        .onChange(of: cards == nil) { _, closed in
            guard closed else { return }
            linkFocused = true
            linkHeard = true
        }
        .onDisappear { cards?.close() }
    }

    private var link: some View {
        Button("One by one ›", action: open)
            .roomLink(accent)
            .font(RoomTokens.Typography.body)
            .focused($linkFocused)
            .accessibilityFocused($linkHeard)
            .accessibilityLabel("One by one")
            .accessibilityHint("Goes through your big files one at a time")
            .accessibilityIdentifier("RoomOneByOne")
    }

    private func open() {
        // The link can be quicker than a request still waiting, which would open the cards again after Done.
        cleanUp.forgetOneByOne()
        Task {
            // A keep made before the saved ones are read would write over them.
            await keeps.load()
            let waiting = RoomCleanUpModel.cards(rows())
            guard cards == nil, cache.canEditSelection, !cache.isAfterRestore, !waiting.isEmpty else { return }
            let home = insights.suggestedHome
            let model = RoomOneByOneModel(
                cleanUp: cleanUp, cache: cache, developer: developer, diskMap: insights.diskMap, store: keeps, rows: rows,
                toggle: toggle, read: { await $0.current(under: home) },
                dropped: { Self.announce(RoomOneByOneWords.dropped, priority: .high) })
            model.start(waiting)
            withAnimation(RoomTokens.Motion.fade) { cards = model }
        }
    }

    private func close() {
        cards?.close()
        withAnimation(RoomTokens.Motion.fade) { cards = nil }
    }

    /// The next card is read out at once, so what must be heard before it comes first and the rest waits.
    private static func announce(_ words: String, priority: AttributeScopes.AccessibilityAttributes.AnnouncementPriorityAttribute.Value) {
        var spoken = AttributedString(words)
        spoken.accessibilitySpeechAnnouncementPriority = priority
        AccessibilityNotification.Announcement(spoken).post()
    }
}

/// One big file at a time: what it is, and Trash, Later or Keep. Trash is the list's tick, so nothing moves here.
struct RoomOneByOneView: View {
    let model: RoomOneByOneModel
    let home: URL
    let enabled: Bool
    let covered: Bool
    let close: () -> Void

    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @Environment(\.roomMotion) private var motion
    @FocusState private var cardFocused: Bool
    @AccessibilityFocusState private var heard: UUID?
    @State private var lookable: URL?

    private var current: RoomSortItem? { model.session.current }
    private var canChoose: Bool { enabled && !covered }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading
            GeometryReader { area in
                ScrollView { stage(area.size) }
            }
        }
        .onExitCommand { if !covered { close() } }
        .onKeyPress(keys: [.leftArrow, .downArrow, .rightArrow, "z"], phases: [.down, .repeat], action: key)
        .onChange(of: canChoose, initial: true) { _, canChoose in model.isPaused = !canChoose }
        .onChange(of: covered, initial: true) { _, covered in
            guard !covered else { return }
            cardFocused = true
            heard = model.cardID
        }
        .task(id: hide.isOn ? nil : current) { await look() }
    }

    private var heading: some View {
        HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.inner) {
            HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.tight) {
                Text(RoomCleanUpItem.Part.untouched.title)
                    .font(RoomTokens.Screen2.listName)
                    .foregroundStyle(RoomTokens.Ink.graphite)
                Text("· \(model.session.left) left")
                    .font(RoomTokens.Typography.captionNumeric)
                    .foregroundStyle(RoomTokens.Ink.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(RoomCleanUpItem.Part.untouched.title), \(model.session.left) left")
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: RoomTokens.Space.row)
            Button("Done", action: close)
                .roomLink(accent)
                .font(RoomTokens.Typography.body)
                .accessibilityHint("Returns to the list")
                .accessibilityIdentifier("RoomOneByOneDone")
        }
    }

    private func stage(_ area: CGSize) -> some View {
        let tokens = RoomTokens.Sort.self
        let width = min(area.width, tokens.previewWidth)
        let preview = CGSize(width: max(1, width - 2 * RoomTokens.Space.inner),
                             height: min(tokens.previewHeight, max(tokens.previewMinHeight, area.height - tokens.cardDetailsHeight)))
        return VStack(spacing: RoomTokens.Space.group) {
            card(preview)
            VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
                choices
                shortcuts
                Group {
                    if model.lastDropped { Text(RoomOneByOneWords.dropped).accessibilityHidden(true) }
                    if model.keepWriteFailed { Text("Room couldn’t remember your last Keep choice.") }
                }
                .font(RoomTokens.Typography.caption)
                .foregroundStyle(RoomTokens.Ink.secondary)
            }
        }
        .frame(width: width)
        .frame(maxWidth: .infinity)
        // Room for the card's shadow and focus ring, which the scroll view would cut.
        .padding(.top, RoomTokens.Space.inner)
    }

    /// What takes the keys stays mounted while cards come and go.
    private func card(_ preview: CGSize) -> some View {
        ZStack {
            if let item = current {
                RoomOneByOneCard(model: model, cardID: model.cardID, item: item, preview: preview, home: home,
                                 canChoose: canChoose, focus: { cardFocused = true }, choose: choose)
                    .accessibilityFocused($heard, equals: model.cardID)
                    .id(model.cardID)
                    .transition(RoomOneByOneExit(model: model, moves: motion.isFull))
            }
        }
        .animation(RoomTokens.Motion.fade, value: model.cardID)
        .contentShape(.focusEffect, RoundedRectangle(cornerRadius: RoomTokens.Screen2.planRadius))
        .focusable()
        .focused($cardFocused)
        .roomQuickLook(current?.previewURL(hide: hide), focusedRow: { $cardFocused.wrappedValue }) { EmptyView() }
    }

    private var choices: some View {
        HStack(spacing: RoomTokens.Space.inner) {
            choice("Trash", arrow: "arrow.left", hint: "Left Arrow", .trash)
            choice("Later", arrow: "arrow.down", hint: "Down Arrow", .later)
            choice("Keep", arrow: "arrow.right", hint: "Right Arrow", .keep)
        }
        .disabled(!enabled)
    }

    private func choice(_ title: String, arrow: String, hint: String, _ choice: RoomSortSession.Choice) -> some View {
        let cardID = model.cardID
        return Button {
            cardFocused = true
            Task { await choose(choice, forCard: cardID) }
        } label: {
            HStack(spacing: RoomTokens.Space.tight) {
                // Each arrow is on the side its key points to.
                if choice == .keep { Text(title) }
                Image(systemName: arrow)
                    .font(RoomTokens.Typography.caption)
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .accessibilityHidden(true)
                if choice != .keep { Text(title) }
            }
            .font(RoomTokens.Typography.bodyStrong)
            .frame(maxWidth: .infinity, minHeight: RoomTokens.Sort.choiceHeight)
            .contentShape(Rectangle())
        }
        .roomSecondary()
        .accessibilityLabel(title)
        .accessibilityHint(hint)
    }

    private var shortcuts: some View {
        HStack(spacing: RoomTokens.Space.group) {
            if let url = current?.previewURL(hide: hide), url == lookable {
                Text("Space to look").foregroundStyle(RoomTokens.Ink.secondary)
            }
            Button("⌘Z undo", action: undo)
                .roomLink(accent)
                .disabled(!enabled || !model.session.canUndo)
                .accessibilityLabel("Undo last choice")
            Spacer(minLength: 0)
            if !hide.masksNow, let url = current?.url {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .roomLink(accent)
            }
        }
        .font(RoomTokens.Typography.caption)
    }

    private func choose(_ choice: RoomSortSession.Choice, forCard card: UUID) async {
        guard canChoose else { return }
        await model.choose(choice, forCard: card)
        if model.cardID != card { heard = model.cardID }
    }

    private func undo() {
        guard canChoose else { return }
        cardFocused = true
        model.undo()
        heard = model.cardID
    }

    private func key(_ press: KeyPress) -> KeyPress.Result {
        guard canChoose else { return .ignored }
        if press.key == "z" {
            guard press.modifiers.contains(.command), press.modifiers.isDisjoint(with: [.option, .control, .shift]),
                  model.session.canUndo else { return .ignored }
            if press.phase == .down { undo() }
            return .handled
        }
        // An arrow key always comes with modifiers of its own.
        guard press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
        let choice: RoomSortSession.Choice
        switch press.key {
        case .leftArrow: choice = .trash
        case .downArrow: choice = .later
        case .rightArrow: choice = .keep
        default: return .ignored
        }
        // Holding a key down is one choice.
        if press.phase == .down {
            let cardID = model.cardID
            Task { await choose(choice, forCard: cardID) }
        }
        return .handled
    }

    /// Whether Space has anything to show: a file on this Mac that Room may read.
    private func look() async {
        lookable = nil
        guard let url = current?.previewURL(hide: hide) else { return }
        let scope = RoomFileAccess.shared.scope(for: url)
        let eligible = await Task.detached(priority: .utility) { [home] in
            let held = scope?.startAccessingSecurityScopedResource() == true
            defer { if held { scope?.stopAccessingSecurityScopedResource() } }
            return (try? withoutDatalessMaterialization {
                localSortMetadata(url, under: home) != nil && RoomPreviewEligibility.canRead(url)
            }) ?? false
        }.value
        if !Task.isCancelled, eligible { lookable = url }
    }
}

private struct RoomOneByOneCard: View {
    let model: RoomOneByOneModel
    let cardID: UUID
    let item: RoomSortItem
    let preview: CGSize
    let home: URL
    let canChoose: Bool
    let focus: () -> Void
    let choose: (RoomSortSession.Choice, UUID) async -> Void

    @Environment(\.roomHide) private var hide
    @Environment(\.roomMotion) private var motion
    @State private var drag: CGFloat = 0

    var body: some View {
        let words = RoomOneByOneWords(item, home: home, now: .now)
        let shape = RoundedRectangle(cornerRadius: RoomTokens.Screen2.planRadius)
        VStack(spacing: RoomTokens.Space.inner) {
            RoomSortPreview(item: item, size: preview, home: home, radius: RoomTokens.Radius.row)
                .overlay { if drag != 0 { direction } }
            details(words)
        }
        .padding(RoomTokens.Space.inner)
        .background {
            // On the shape alone, or the words and the picture would cast one too.
            shape.fill(RoomTokens.Surface.group)
                .shadow(color: RoomTokens.Surface.panelShadow, radius: RoomTokens.Nav.panelShadowRadius,
                        y: RoomTokens.Nav.panelShadowY)
        }
        .background { RoomSortScrollGesture(update: slide, finish: drop) }
        .contentShape(shape)
        .onTapGesture(perform: focus)
        .gesture(DragGesture(minimumDistance: RoomTokens.Sort.dragStart)
            .onChanged { slide(sideways($0)) }
            .onEnded { drop(sideways($0)) })
        .offset(x: motion.isFull ? drag * RoomTokens.Sort.dragTravel : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.spoken(home: home, now: .now, hide: hide))
        .accessibilityHint(words.caution)
        .accessibilityIdentifier("RoomOneByOneCard")
        .accessibilityActions {
            Button("Trash") { Task { await choose(.trash, cardID) } }
            Button("Later") { Task { await choose(.later, cardID) } }
            Button("Keep") { Task { await choose(.keep, cardID) } }
        }
    }

    private func details(_ words: RoomOneByOneWords) -> some View {
        VStack(spacing: RoomTokens.Space.tight) {
            RoomMaskable(words.name, kind: .name)
                .font(RoomTokens.Typography.section)
                .foregroundStyle(RoomTokens.Ink.graphite)
                .truncationMode(.middle)
            HStack(spacing: RoomTokens.Space.tight) {
                ForEach(Array(words.detail.enumerated()), id: \.offset) { index, part in
                    if index > 0 { Text("·") }
                    RoomMaskable(part.text, kind: part.kind)
                }
            }
            .font(RoomTokens.Typography.body)
            .foregroundStyle(RoomTokens.Ink.secondary)
            Text(words.caution)
                .font(RoomTokens.Typography.caption)
                .foregroundStyle(RoomTokens.Ink.secondary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity)
    }

    private var direction: some View {
        Text(drag < 0 ? "Trash" : "Keep")
            .font(RoomTokens.Typography.bodyStrong)
            .foregroundStyle(RoomTokens.Ink.graphite)
            .padding(.horizontal, RoomTokens.Space.group)
            .padding(.vertical, RoomTokens.Space.row)
            .background(RoomTokens.Surface.canvas, in: Capsule())
            .opacity(min(1, abs(drag) / RoomTokens.Sort.swipeThreshold))
            .accessibilityHidden(true)
    }

    private func sideways(_ value: DragGesture.Value) -> CGFloat {
        abs(value.translation.width) > abs(value.translation.height) ? value.translation.width : 0
    }

    private var takesSwipes: Bool { canChoose && !model.isReading && model.cardID == cardID }

    private func slide(_ distance: CGFloat) {
        if takesSwipes { drag = distance }
    }

    private func drop(_ distance: CGFloat) {
        guard takesSwipes else { return }
        guard abs(distance) >= RoomTokens.Sort.swipeThreshold else { return settle() }
        focus()
        Task {
            await choose(distance < 0 ? .trash : .keep, cardID)
            // Not taken after all, so the card is still here.
            if model.cardID == cardID { settle() }
        }
    }

    private func settle() {
        withAnimation(motion.animation(RoomTokens.Motion.quick)) { drag = 0 }
    }
}

/// A chosen card goes a short way towards its choice as it fades. The next one only fades in, and so does everything
/// when motion is reduced. The card that leaves was drawn before the choice, so the choice is read as it goes.
private struct RoomOneByOneExit: Transition {
    let model: RoomOneByOneModel
    let moves: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .offset(phase == .didDisappear && moves ? way : .zero)
    }

    private var way: CGSize {
        let far = RoomTokens.Sort.cardExit
        return switch model.lastChoice {
        case .trash: CGSize(width: -far, height: 0)
        case .later: CGSize(width: 0, height: far)
        case .keep: CGSize(width: far, height: 0)
        case nil: .zero
        }
    }
}
#endif
