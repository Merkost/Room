import AppKit
import RoomCore
import SwiftUI

struct RoomSortView: View {
    let model: RoomSortModel
    let home: URL
    let folderTrash: RoomFolderTrashModel
    var ignored: RoomIgnoreStore? = nil
    var hasMap = true
    var isScanning = false
    var isCurrentMap: () -> Bool = { true }
    var canScan = true
    var scan: () -> Void = {}
    var stop: () -> Void = {}
    let close: () -> Void
    var moved: (FolderTrashReceipt) -> Void = { _ in }

    @Environment(\.roomScreenInsets) private var insets
    @Environment(\.roomScreenSize) private var screenSize
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @Environment(\.roomMotion) private var motion
    @Environment(\.roomBehindSheet) private var behindSheet
    @FocusState private var cardFocused: Bool
    @State private var review: ReviewPresentation?
    @State private var drag: CGFloat = 0
    @State private var previewFrame = CGRect.zero
    @State private var pileFrame = CGRect.zero
    @State private var flight: Flight?
    @State private var lookable: URL?

    private struct Flight: Equatable {
        let id = UUID()
        let item: RoomSortItem
        let from: CGRect
        let toward: CGPoint
        var arrived = false
    }

    private struct ReviewPresentation: Identifiable {
        let review: RoomFolderTrashModel.Review
        let pile: [RoomSortItem]
        let revision: UUID?
        var id: UUID { review.id }
    }

    private var session: RoomSortSession { model.session }
    private var isReady: Bool { hasMap && !model.isLoading && isCurrentMap() }
    private var isFinished: Bool { isReady && session.current == nil && session.startedWithItems }
    private var headerWidth: CGFloat {
        let width = screenSize.width - insets.leading - insets.trailing
        let tokens = RoomTokens.Sort.self
        return width < tokens.wideStage ? tokens.previewWidth : tokens.previewWidth + tokens.pileWidth + RoomTokens.Space.breath1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            header
                .frame(maxWidth: headerWidth)
                .frame(maxWidth: .infinity)
            GeometryReader { geometry in
                ScrollView {
                    stage(size: geometry.size)
                }
            }
        }
        .padding(.top, RoomTokens.Screen2.headlineTop)
        .padding(.leading, insets.leading)
        .padding(.trailing, insets.trailing)
        .padding(.bottom, insets.bottom)
        .roomDock(mainAction)
        .onExitCommand { if !behindSheet && review == nil { close() } }
        .onKeyPress(keys: [.leftArrow, .downArrow, .rightArrow, "z"], phases: [.down, .repeat], action: key)
        .onChange(of: model.cardID, initial: true) { _, _ in
            drag = 0
            focusCard()
        }
        .onChange(of: isReady) { _, ready in
            if !ready {
                drag = 0
                flight = nil
                if !folderTrash.isMoving { review = nil }
            }
        }
        .onChange(of: motion.isFull) { _, full in
            if !full { flight = nil }
        }
        .onChange(of: hide.isOn) { _, _ in flight = nil }
        .onChange(of: behindSheet) { _, shown in if !shown { focusCard() } }
        .task(id: isReady && !hide.isOn ? session.current : nil) {
            lookable = nil
            guard isReady, let url = session.current?.previewURL(hide: hide) else { return }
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
        .sheet(item: $review, onDismiss: focusCard) { presentation in
            RoomFolderReviewSheet(review: presentation.review, model: folderTrash, stillAllowed: { _ in
                guard isReady, !RoomHideControl.shared.state.masksNow else { return false }
                return model.canReview(presentation.pile, revision: presentation.revision, rules: ignored?.rules ?? [],
                                       trashed: folderTrash.trashedPaths)
            }) { receipt, _ in
                if let receipt {
                    model.apply(receipt)
                    moved(receipt)
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Screen2.supportingGap) {
            HStack(alignment: .top, spacing: RoomTokens.Space.group) {
                RoomHeadlineView(headline: .words(RoomCommandBar.Action.sortThrough.title), compact: true)
                Spacer()
                HStack(spacing: RoomTokens.Space.row) {
                    if isReady, session.current != nil {
                        Text("\(session.position) of \(session.queue.count)")
                            .font(RoomTokens.Typography.captionNumeric)
                            .foregroundStyle(RoomTokens.Ink.secondary)
                            .accessibilityLabel("Item \(session.position) of \(session.queue.count)")
                    }
                    Button(action: close) {
                        Image(systemName: "xmark").frame(minWidth: RoomTokens.Sort.closeTarget,
                                                        minHeight: RoomTokens.Sort.closeTarget)
                    }
                    .buttonStyle(RoomHoverButtonStyle(cornerRadius: RoomTokens.Screen2.iconRadius))
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .accessibilityLabel("Close Sort through")
                    .help("Close Sort through")
                }
                .fixedSize()
            }
            Text("Biggest first. Nothing moves until you review.")
                .font(RoomTokens.Screen2.supporting)
                .foregroundStyle(RoomTokens.Ink.secondary)
                .lineLimit(1)
        }
    }

    private func stage(size: CGSize) -> some View {
        let tokens = RoomTokens.Sort.self
        let compact = size.width < tokens.wideStage
        let width = min(size.width, isFinished && !compact ? tokens.finishedWidth : tokens.previewWidth)
        let height = min(tokens.previewHeight, max(tokens.previewMinHeight,
                         size.height - (compact ? tokens.compactDetailsHeight : tokens.wideDetailsHeight)))
        let layout = compact
            ? AnyLayout(VStackLayout(alignment: .center, spacing: RoomTokens.Space.row))
            : AnyLayout(HStackLayout(alignment: isFinished ? .center : .top, spacing: RoomTokens.Space.breath1))

        return layout {
            work(width: width, height: height)
                .frame(width: width)
            RoomSortPile(session: session, compact: compact, isReady: isReady)
                .frame(width: compact ? width : tokens.pileWidth)
                .frame(height: compact ? tokens.compactPileHeight : height)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(tokens.stageSpace)) }, action: { pileFrame = $0 })
        }
        .frame(minHeight: size.height, alignment: isFinished ? .center : .top)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topLeading) {
            if let flight {
                RoomSortPreview(item: flight.item, size: flight.from.size, home: home)
                    .scaleEffect(flight.arrived ? tokens.flightScale : 1)
                    .opacity(flight.arrived ? 0 : 1)
                    .position(flight.arrived ? flight.toward : CGPoint(x: flight.from.midX, y: flight.from.midY))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .task(id: flight.id) { await movePreview(flight.id) }
            }
        }
        .coordinateSpace(.named(tokens.stageSpace))
    }

    @ViewBuilder private func work(width: CGFloat, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            focusTarget(width: width, height: height)
            if isReady, let item = session.current {
                choices
                shortcuts(item)
            }
            if model.keepWriteFailed {
                Text("Room couldn’t remember your last Keep choice.")
                    .font(RoomTokens.Typography.caption)
                    .foregroundStyle(RoomTokens.Ink.secondary)
            }
        }
    }

    /// Keep the key target mounted as cards change, including when undo brings a card back from the end state.
    private func focusTarget(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            if isReady, let item = session.current {
                card(item, size: CGSize(width: width, height: height), cardID: model.cardID)
                    .id(model.cardID)
                    .transition(.opacity)
            } else {
                summary(height: height)
                    .transition(.opacity)
            }
        }
        .focusable()
        .focused($cardFocused)
        .roomQuickLook(isReady ? session.current?.previewURL(hide: hide) : nil,
                       focusedRow: { $cardFocused.wrappedValue }) { EmptyView() }
    }

    private func card(_ item: RoomSortItem, size: CGSize, cardID: UUID) -> some View {
        let shape = RoundedRectangle(cornerRadius: RoomTokens.Screen2.planRadius)
        return VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            RoomSortPreview(item: item, size: size, home: home)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(RoomTokens.Sort.stageSpace)) },
                                  action: { previewFrame = $0 })
                .overlay {
                    if drag != 0 {
                        Text(drag < 0 ? "To Trash" : "Keep")
                            .font(RoomTokens.Typography.bodyStrong)
                            .foregroundStyle(RoomTokens.Ink.graphite)
                            .padding(.horizontal, RoomTokens.Space.group)
                            .padding(.vertical, RoomTokens.Space.row)
                            .background(RoomTokens.Surface.canvas, in: Capsule())
                            .opacity(min(1, abs(drag) / RoomTokens.Sort.swipeThreshold))
                            .accessibilityHidden(true)
                    }
                }
                .background {
                    RoomSortScrollGesture(update: { slide($0, forCard: cardID) }, finish: { drop($0, forCard: cardID) })
                }
                .contentShape(shape)
                .gesture(DragGesture(minimumDistance: RoomTokens.Sort.dragStart)
                    .onChanged { value in
                        slide(abs(value.translation.width) > abs(value.translation.height) ? value.translation.width : 0,
                              forCard: cardID)
                    }
                    .onEnded { value in
                        drop(abs(value.translation.width) > abs(value.translation.height) ? value.translation.width : 0,
                             forCard: cardID)
                    })
                .offset(x: motion.isFull ? drag * RoomTokens.Sort.dragTravel : 0)
            details(item)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.spoken(home: home, now: .now, hide: hide))
        .accessibilityHint(session.failures[item.id].map { failure in
            hide.masksNow ? "This item didn’t move." : failure
        } ?? "")
        .accessibilityIdentifier("RoomSortCard")
        .accessibilityActions {
            Button("To Trash") { choose(.trash, forCard: cardID) }
            Button("Later") { choose(.later, forCard: cardID) }
            Button("Keep") { choose(.keep, forCard: cardID) }
        }
    }

    private func details(_ item: RoomSortItem) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            RoomMaskable(item.name, kind: .name)
                .font(RoomTokens.Typography.section)
                .foregroundStyle(RoomTokens.Ink.graphite)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: RoomTokens.Space.tight) {
                RoomMaskable(RoomFormat.gb(item.bytes))
                Text("·")
                RoomMaskable(item.place(in: home), kind: .name)
                Text("·")
                RoomMaskable(item.age(now: .now))
            }
            .font(RoomTokens.Typography.body)
            .foregroundStyle(RoomTokens.Ink.secondary)
            .lineLimit(1)
            Text(item.installer ? "An installer you can probably download again." : "This may be your only copy.")
                .font(RoomTokens.Typography.caption)
                .foregroundStyle(RoomTokens.Ink.secondary)
            if let failure = session.failures[item.id] {
                Text(hide.masksNow ? "This item didn’t move." : failure)
                    .font(RoomTokens.Typography.caption)
                    .foregroundStyle(RoomTokens.Ink.secondary)
            }
        }
    }

    private var choices: some View {
        HStack(spacing: RoomTokens.Space.inner) {
            choice("To Trash", arrow: "arrow.left", hint: "Left Arrow", .trash)
            choice("Later", arrow: "arrow.down", hint: "Down Arrow", .later)
            choice("Keep", arrow: "arrow.right", hint: "Right Arrow", .keep)
        }
    }

    private func choice(_ title: String, arrow: String, hint: String, _ decision: RoomSortSession.Choice) -> some View {
        let cardID = model.cardID
        return Button { choose(decision, forCard: cardID) } label: {
            HStack(spacing: RoomTokens.Space.tight) {
                Text(title).font(RoomTokens.Typography.bodyStrong)
                Image(systemName: arrow)
                    .font(RoomTokens.Typography.caption)
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: RoomTokens.Sort.choiceHeight)
            .contentShape(Rectangle())
        }
        .roomSecondary()
        .accessibilityLabel(title)
        .accessibilityHint(hint)
    }

    private func shortcuts(_ item: RoomSortItem) -> some View {
        HStack(spacing: RoomTokens.Space.group) {
            if let url = item.previewURL(hide: hide), url == lookable {
                Text("Space to look").foregroundStyle(RoomTokens.Ink.secondary)
            }
            undoButton
            Spacer(minLength: 0)
            if !hide.masksNow {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                    .roomLink(accent)
            }
        }
        .font(RoomTokens.Typography.caption)
    }

    private var undoButton: some View {
        Button("⌘Z undo", action: undo)
            .roomLink(accent)
            .disabled(!session.canUndo)
            .accessibilityLabel("Undo last choice")
    }

    private func summary(height: CGFloat) -> some View {
        VStack(alignment: isFinished ? .center : .leading, spacing: RoomTokens.Space.row) {
            if !isReady {
                Text(hasMap ? "Finding big files…" : isScanning ? "Scanning your home folder…" : "Start with your home map")
                    .font(RoomTokens.Screen2.sheetTitle)
                    .accessibilityAddTraits(.isHeader)
                if !hasMap, !isScanning {
                    Text("Scan your home folder to find big files you haven’t changed in a while.")
                        .foregroundStyle(RoomTokens.Ink.secondary)
                }
            } else {
                Text(session.startedWithItems ? "That’s all of them" : "No big files left to sort")
                    .font(RoomTokens.Screen2.sheetTitle)
                    .accessibilityAddTraits(.isHeader)
                if isFinished {
                    Text("\(session.pile.count) going to Trash · \(session.kept.count) kept · \(session.later.count) set aside")
                        .foregroundStyle(RoomTokens.Ink.secondary)
                }
                if !session.later.isEmpty {
                    Button("Go through the ones set aside") {
                        guard isReady else { return }
                        withAnimation(RoomTokens.Motion.fade) { model.retryLater() }
                    }
                    .roomLink(accent)
                }
                if session.canUndo { undoButton.font(RoomTokens.Typography.caption) }
                ForEach(session.pile.filter { session.failures[$0.id] != nil }) { item in
                    VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                        RoomMaskable(item.name, kind: .name).font(RoomTokens.Typography.bodyStrong)
                        Text(hide.masksNow ? "This item didn’t move." : session.failures[item.id] ?? "")
                            .foregroundStyle(RoomTokens.Ink.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .font(RoomTokens.Typography.body)
        .multilineTextAlignment(isFinished ? .center : .leading)
        .frame(maxWidth: .infinity, minHeight: height, alignment: isFinished ? .center : .leading)
    }

    private var mainAction: RoomDockAction {
        if !hasMap {
            if isScanning {
                return RoomDockAction(title: "Stop", filled: false, stops: true, identifier: "RoomSortStop", perform: stop)
            }
            return RoomDockAction(title: "Scan home folder", symbol: "magnifyingglass", enabled: canScan,
                                  identifier: "RoomSortScan", perform: scan)
        }
        let hasPile = isReady && !session.pile.isEmpty
        return RoomDockAction(title: "Review", figure: hasPile && !hide.masksNow ? RoomFormat.gb(session.pileBytes) : nil,
                              symbol: "arrow.right", filled: hasPile, enabled: hasPile && !hide.masksNow && folderTrash.canMove,
                              waiting: !hasPile, hint: hide.masksNow ? "Show names to review items before moving them." : nil,
                              identifier: "RoomSortReview", perform: openReview)
    }

    private func openReview() {
        guard isReady, review == nil, !behindSheet, !hide.masksNow, folderTrash.canMove else { return }
        let pile = session.pile
        if let named = folderTrash.review(sortPile: pile) {
            review = ReviewPresentation(review: named, pile: pile, revision: model.loadedMapRevision)
        }
    }

    private func focusCard() {
        guard !behindSheet, review == nil else { return }
        cardFocused = true
    }

    private func key(_ press: KeyPress) -> KeyPress.Result {
        guard isReady, !behindSheet, review == nil else { return .ignored }
        if press.key == "z", press.modifiers == .command, session.canUndo {
            if press.phase == .down { undo() }
            return .handled
        }
        guard session.current != nil, press.modifiers.isEmpty else { return .ignored }
        let choice: RoomSortSession.Choice
        switch press.key {
        case .leftArrow: choice = .trash
        case .downArrow: choice = .later
        case .rightArrow: choice = .keep
        default: return .ignored
        }
        if press.phase == .down { choose(choice, forCard: model.cardID) }
        return .handled
    }

    private func slide(_ distance: CGFloat, forCard cardID: UUID) {
        guard isReady, !behindSheet, review == nil, model.cardID == cardID else { return }
        drag = distance
    }

    private func drop(_ distance: CGFloat, forCard cardID: UUID) {
        guard isReady, !behindSheet, review == nil, model.cardID == cardID else { return }
        guard abs(distance) >= RoomTokens.Sort.swipeThreshold else {
            withAnimation(motion.animation(RoomTokens.Motion.quick)) { drag = 0 }
            return
        }
        choose(distance < 0 ? .trash : .keep, forCard: cardID)
    }

    private func choose(_ choice: RoomSortSession.Choice, forCard cardID: UUID) {
        guard isReady, review == nil, !behindSheet, model.cardID == cardID, let item = session.current else { return }
        if choice == .trash, motion.isFull, !previewFrame.isEmpty, !pileFrame.isEmpty {
            let from = previewFrame.offsetBy(dx: drag * RoomTokens.Sort.dragTravel, dy: 0)
            flight = Flight(item: item, from: from, toward: CGPoint(x: pileFrame.midX, y: pileFrame.midY))
        }
        withAnimation(RoomTokens.Motion.fade) { model.choose(choice, forCard: cardID) }
        drag = 0
        focusCard()
    }

    private func movePreview(_ id: UUID) async {
        await Task.yield()
        guard !Task.isCancelled, flight?.id == id else { return }
        withAnimation(RoomTokens.Motion.ui, completionCriteria: .logicallyComplete) {
            flight?.arrived = true
        } completion: {
            if flight?.id == id { flight = nil }
        }
    }

    private func undo() {
        guard isReady, review == nil, !behindSheet else { return }
        flight = nil
        withAnimation(RoomTokens.Motion.fade) { model.undo() }
        focusCard()
    }
}
