import RoomCore
import SwiftUI

/// What the panel beside Clean Up's list says and offers. Pure, so each case is tested without a window.
nonisolated struct RoomCleanUpPanelState: Equatable, Sendable {
    /// What the main button and its neighbour do. Only `ready` lets Room pick, and `undo` puts Undo where Clear is.
    enum Pick: Equatable, Sendable { case ready, undo, noScan, nothingMissing, nothingLeft, hidden }

    /// What else could help. One with nothing in it isn't passed.
    enum Help: Equatable, Sendable {
        case bigFiles(Int), share(Int64), cloud, trash(Int64)

        /// The App Store edition ticks big files on the Disk Map, so nothing is counted for it here.
        func title(store: Bool = RoomCleanUpPanelState.isStore) -> String {
            switch self {
            case .bigFiles where store: "See large files on Disk Map ›"
            case .bigFiles(let count): count == 1 ? "Go through 1 big file ›" : "Go through \(count.formatted()) big files ›"
            case .share(let bytes): "Share space, up to \(RoomCleanUpPanelState.size(bytes)) ›"
            case .cloud: "See iCloud downloads ›"
            case .trash(let bytes): "\(RoomCleanUpPanelState.size(bytes)) is waiting in Trash ›"
            }
        }

        fileprivate var trashBytes: Int64 { if case .trash(let bytes) = self { bytes } else { 0 } }
    }

    /// The words in the ring. The sizes are the ones shown.
    enum Middle: Equatable, Sendable { case none, places(Int), chosen(Int64, of: Int64), inTrash(Int64) }

    let middle: Middle
    let pick: Pick
    let help: [Help]
    /// "8 GB short", "You have 100 GB free" or "You have 142 GB free, that’s enough".
    let line: String?
    /// Something is missing and Room has nothing left to add.
    let isShort: Bool
    /// Nothing is ticked, and something Room moved is still in this disk's Trash.
    let waitsInTrash: Bool
    /// False where the dock's own button opens it.
    let opensTrash: Bool
    /// "You have 64 GB free now, up to 92 GB after that."
    let trashLine: String?
    /// The ring in words, for VoiceOver.
    let spoken: String?

    /// `help` holds what waits in Trash as well, so there is one sum for the ring and for its line.
    init(amount: RoomSpaceAmount?, reached: Int64?, reading: RoomSpaceAmount.Reading?, disk: RoomVolumeCapacity?,
         hasScan: Bool, canAdd: Bool, picked: Bool, places: Int = 0, help offered: [Help], dockOpensTrash: Bool = false,
         hide: RoomHideState) {
        let hidden = hide.masksNow
        let waiting = RoomCleanUpList.sum(offered.lazy.map(\.trashBytes))
        let figures = reading.flatMap { $0.isEnough ? nil : Figures($0) }
        let isMissing = (reading?.missing ?? 0) > 0
        isShort = !hidden && amount != nil && hasScan && isMissing && !canAdd
        waitsInTrash = places == 0 && waiting > 0
        opensTrash = waitsInTrash && !dockOpensTrash

        pick = if hidden { .hidden }
            else if picked { .undo }
            else if !isMissing { .nothingMissing }
            else if !hasScan { .noScan }
            else { canAdd ? .ready : .nothingLeft }

        guard !hidden else {
            (middle, help, line, trashLine, spoken) = (.none, [], nil, nil, nil)
            return
        }

        if waitsInTrash {
            middle = .inTrash(waiting)
            spoken = "\(RoomFormat.tenths(waiting)) in Trash"
        } else if let figures {
            middle = .chosen(figures.chosen, of: figures.needed)
            spoken = figures.spoken
        } else if places > 0 {
            middle = .places(places)
            spoken = "\(places == 1 ? "1 place" : "\(places.formatted()) places") chosen"
        } else {
            (middle, spoken) = (.none, nil)
        }

        // The panel says it itself while nothing is ticked.
        let trash: [Help] = waiting > 0 && figures != nil && !waitsInTrash ? [.trash(waiting)] : []
        help = (isShort ? offered.filter { $0.trashBytes == 0 } : []) + trash

        line = if amount != nil, let reading, let disk, reading.isEnough {
            "You have \(RoomReviewReclaim.freeFigure(disk.freeBytes)) free, that’s enough"
        } else if isShort, let figures {
            "\(RoomFormat.gigabytes(figures.missing)) GB short"
        } else if amount == nil, let reached, let disk, disk.freeBytes >= reached {
            "You have \(RoomReviewReclaim.freeFigure(disk.freeBytes)) free"
        } else {
            nil
        }

        if waitsInTrash, let disk {
            let now = RoomReviewReclaim.freeFigure(disk.freeBytes)
            let after = disk.projectedFree(gaining: waiting, from: disk.device).map(RoomReviewReclaim.freeFigure) ?? now
            trashLine = after == now ? "You have \(now) free now." : "You have \(now) free now, up to \(after) after that."
        } else {
            trashLine = nil
        }
    }

    /// The reading as people see it, in tenths of a gigabyte. What is missing is counted from the figures shown, so the
    /// ring and the line under it always add up. Rounding never hides that something is missing.
    private struct Figures {
        let needed: Int64
        let chosen: Int64
        let waiting: Int64
        let missing: Int64

        init(_ reading: RoomSpaceAmount.Reading) {
            func down(_ bytes: Int64) -> Int64 { bytes - bytes % RoomCleanUpPanelState.tenth }
            let ticked = RoomCleanUpList.sum(reading.parts.values.lazy.map(down))
            needed = down(min(reading.needed, .max - RoomCleanUpPanelState.tenth) + RoomCleanUpPanelState.tenth - 1)
            waiting = down(reading.waiting)
            chosen = reading.missing > 0 ? ticked : max(ticked, needed - waiting)
            missing = reading.missing > 0 ? needed - chosen - waiting : 0
        }

        var spoken: String {
            var words = "\(RoomFormat.gigabytes(chosen)) of \(RoomFormat.gigabytes(needed)) GB chosen"
            if waiting > 0 { words += ", \(RoomFormat.gigabytes(waiting)) GB in Trash" }
            if missing > 0 { words += ", \(RoomFormat.gigabytes(missing)) GB missing" }
            return words
        }
    }

    private static let tenth: Int64 = 100_000_000

    /// Never more than there is.
    private static func size(_ bytes: Int64) -> String {
        RoomFormat.tenths(bytes >= 1_000_000_000 ? bytes - bytes % tenth : bytes)
    }
}

nonisolated extension RoomCleanUpPanelState {
    #if ROOM_APP_STORE
    static let isStore = true
    #else
    static let isStore = false
    #endif

    static let noScanLine = "Pick for me waits for the scan."

    /// The person's big files and old installers on this disk that can be ticked and aren't.
    static func bigFiles(_ items: [RoomCleanUpItem], on disk: RoomVolumeCapacity?) -> Int {
        items.count { $0.part == .untouched && $0.tickable && !$0.isTicked && disk?.includes(device: $0.scannedDevice) == true }
    }

    /// The one move Put Back can take back. With several, or one that can't go back as it is, History has the answer.
    static func putBack(_ waiting: [RoomActivity]) -> RoomActivity? {
        guard waiting.count == 1, let receipt = waiting.first, receipt.restoreTitle != nil else { return nil }
        return receipt
    }

    /// The largest amount the field takes, in whole gigabytes.
    static func highest(capacityBytes: Int64) -> Int64 {
        let bytes = capacityBytes > 0 ? min(capacityBytes, RoomGoalRulerBridge.maximumAmountBytes) : RoomGoalRulerBridge.maximumAmountBytes
        return bytes - bytes % RoomGoalRulerBridge.bytesPerGB
    }

    /// What was typed, in whole gigabytes. A part of one counts as one, so nobody ends up with less than they asked for.
    static func typed(_ text: String, capacityBytes: Int64) -> Int64? {
        guard let bytes = RoomGoalRulerBridge.typedAmount(text, maximum: RoomGoalRulerBridge.maximumAmountBytes) else { return nil }
        let gigabyte = RoomGoalRulerBridge.bytesPerGB
        return min(highest(capacityBytes: capacityBytes), (bytes + gigabyte - 1) / gigabyte * gigabyte)
    }

    /// Ten gigabytes up or down. Nil where that changes nothing or would leave no amount.
    static func stepped(_ bytes: Int64, up: Bool, capacityBytes: Int64) -> Int64? {
        let next = RoomGoalRulerBridge.stepAmount(bytes, key: up ? .pageUp : .pageDown, maximum: highest(capacityBytes: capacityBytes))
        return next > 0 && (up ? next > bytes : next < bytes) ? next : nil
    }
}

/// Where the panel leads outside Clean Up. What this edition doesn't have, or what isn't there right now, is nil.
struct RoomCleanUpDoors {
    struct Share {
        let bytes: Int64
        let place: String
        let open: () -> Void
    }

    var pick: () async -> Void = {}
    var history: () -> Void = {}
    /// Sort through. In the App Store edition, the Disk Map's big untouched files.
    var bigFiles: (() -> Void)?
    var share: Share?
    /// iCloud Drive, where Finder can remove downloads.
    var cloudDrive: URL?
}

/// The amount someone needs, how close the ticks bring them, and what else could help.
struct RoomCleanUpPanel: View {
    struct Actions {
        let setAmount: (Int64?) -> Void
        let pick: () -> Void
        let undo: () -> Void
        let help: (RoomCleanUpPanelState.Help) -> Void
        let openTrash: () -> Void
        let putBack: () -> Void
    }

    let state: RoomCleanUpPanelState
    let selection: RoomCleanUpSelection
    let ring: RoomCleanUpRing
    let amount: RoomSpaceAmount?
    let capacityBytes: Int64
    var progress: RoomDockProgress?
    /// There are places to tick, and none is.
    var hint = false
    var isPicking = false
    /// A scan or a move is running.
    var isBusy = false
    /// Only while Developer's switch is on and there are dependencies to keep.
    var keepDependencies: Binding<Bool>?
    var sharePlace: String?
    let cloud: RoomCloudSearch
    let act: Actions

    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @Environment(\.roomMotion) private var motion
    @FocusState private var typing: Bool
    /// The field is open without an amount in it.
    @State private var asks = false
    @State private var draft = ""
    /// What Escape goes back to.
    @State private var before: Int64?
    /// The height of everything but the ring.
    @State private var besides: CGFloat = 0

    private var showsField: Bool { amount != nil || asks }

    var body: some View {
        GeometryReader { area in
            let side = RoomTokens.CleanUp.ringSide(in: area.size, besides: besides)
            ScrollView {
                VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
                    if showsField { field }
                    RoomCleanUpRingView(ring: ring, side: side, middle: state.middle, spoken: state.spoken, progress: progress)
                        .frame(maxWidth: .infinity)
                    if progress == nil { reading }
                    if showsField { pickRow } else { setLine }
                }
                // The row at the end stays clear of the fade.
                .padding(.bottom, showsField ? RoomTokens.Space.group : 0)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { besides = $0 - side }
                .frame(maxWidth: .infinity, minHeight: area.size.height, alignment: showsField ? .top : .center)
            }
            .scrollBounceBehavior(.basedOnSize)
            .roomScrollFade()
        }
        .animation(motion.animation(RoomTokens.Motion.ui), value: showsField)
        .onChange(of: amount, initial: true) { _, amount in
            if !typing { draft = text(amount) }
        }
        .onChange(of: typing) { _, typing in typing ? begin() : end() }
        .onChange(of: hide.masksNow) { _, masked in if masked { typing = false; asks = false } }
        .onChange(of: isPicking) { was, picking in
            guard was, !picking, let said = state.line ?? state.spoken else { return }
            AccessibilityNotification.Announcement(said).post()
        }
        .task(id: draft) {
            guard typing else { return }
            do { try await Task.sleep(for: RoomTokens.CleanUp.typingPause) } catch { return }
            follow()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("RoomCleanUpPanel")
    }

    // MARK: The amount

    private var field: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            Text("Free space you need")
                .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                .accessibilityHidden(true)
            HStack(spacing: RoomTokens.Space.row) {
                HStack(spacing: 0) {
                    if hide.masksNow {
                        RoomMaskable("\(text(amount)) GB")
                    } else {
                        RoomAmountEditor(draft: $draft, highest: highest, label: "Free space you need in gigabytes",
                                         unitFont: RoomTokens.Screen2.listValue)
                            .textFieldStyle(.plain)
                            .focused($typing)
                            .onSubmit { typing = false }
                            .onExitCommand(perform: revert)
                            .accessibilityIdentifier("RoomCleanUpAmount")
                    }
                    Spacer(minLength: 0)
                }
                .font(RoomTokens.Screen2.listValue)
                .lineLimit(1)
                .padding(.horizontal, RoomTokens.CleanUp.amountPad)
                .frame(maxWidth: .infinity, minHeight: RoomTokens.Control.height)
                .background(RoomTokens.Surface.group, in: .rect(cornerRadius: RoomTokens.Radius.row))
                .overlay {
                    RoundedRectangle(cornerRadius: RoomTokens.Radius.row)
                        .strokeBorder(typing ? accent.text : RoomTokens.Surface.line2)
                }
                .contentShape(Rectangle())
                .onTapGesture { typing = true }
                .help("Type gigabytes or paste a size in MB, GB or TB")
                HStack(spacing: 0) {
                    step(up: false)
                    step(up: true)
                }
                .background(RoomTokens.Surface.tile, in: .rect(cornerRadius: RoomTokens.Radius.row))
            }
        }
        // Opened from its line, the field already holds the cursor.
        .task { if asks { typing = true } }
    }

    private func step(up: Bool) -> some View {
        let next = RoomCleanUpPanelState.stepped(amount?.wanted ?? 0, up: up, capacityBytes: capacityBytes)
        return Button {
            guard let next else { return }
            draft = text(RoomSpaceAmount(wanted: next))
            act.setAmount(next)
        } label: {
            Image(systemName: up ? "plus" : "minus")
                .font(RoomTokens.Typography.bodyStrong)
                .foregroundStyle(next == nil || hide.masksNow ? RoomTokens.Ink.tertiary : RoomTokens.Ink.graphite)
                .frame(width: RoomTokens.CleanUp.stepWidth, height: RoomTokens.Control.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(RoomHoverButtonStyle(cornerRadius: RoomTokens.Radius.row))
        .buttonRepeatBehavior(.enabled)
        .disabled(next == nil || hide.masksNow)
        .accessibilityLabel(up ? "10 GB more" : "10 GB less")
        .accessibilityIdentifier(up ? "RoomCleanUpAmountMore" : "RoomCleanUpAmountLess")
    }

    private var highest: Int {
        Int(RoomCleanUpPanelState.highest(capacityBytes: capacityBytes) / RoomGoalRulerBridge.bytesPerGB)
    }

    private func text(_ amount: RoomSpaceAmount?) -> String {
        amount.map { RoomGoalRulerBridge.gb($0.wanted).formatted(.number.grouping(.never).precision(.fractionLength(0...1))) } ?? ""
    }

    private func begin() {
        asks = true
        before = amount?.wanted
    }

    /// Leaving the field takes what is in it. Left empty it holds no amount, and anything else goes back to what it was.
    private func end() {
        asks = false
        if draft.trimmingCharacters(in: .whitespaces).isEmpty {
            if amount != nil { act.setAmount(nil) }
        } else if let bytes = RoomCleanUpPanelState.typed(draft, capacityBytes: capacityBytes) {
            follow()
            draft = bytes > 0 ? text(RoomSpaceAmount(wanted: bytes)) : ""
        } else {
            draft = text(amount)
        }
    }

    private func follow() {
        guard draft != text(amount), let bytes = RoomCleanUpPanelState.typed(draft, capacityBytes: capacityBytes),
              bytes != amount?.wanted ?? 0 else { return }
        act.setAmount(bytes)
    }

    private func revert() {
        draft = text(before.map(RoomSpaceAmount.init(wanted:)))
        if amount?.wanted != before { act.setAmount(before) }
        typing = false
    }

    private func clear() {
        asks = false
        draft = ""
        act.setAmount(nil)
        typing = false
    }

    private var setLine: some View {
        HStack {
            Text("Need a certain amount?").foregroundStyle(RoomTokens.Ink.secondary)
            Spacer(minLength: RoomTokens.Space.row)
            Button("Set ›") { asks = true }
                .roomLink(accent)
                .fontWeight(.medium)
                .disabled(hide.masksNow)
                .accessibilityLabel("Set the free space you need")
                .accessibilityIdentifier("RoomCleanUpSetAmount")
        }
        .font(RoomTokens.Typography.body)
        .lineLimit(1)
    }

    // MARK: What it comes to

    @ViewBuilder private var reading: some View {
        // Once it falls short, what else could help takes the legend's place. There isn't the height for both.
        if !state.isShort {
            if !selection.groups.isEmpty {
                RoomCleanUpLegend(selection: selection, tenths: showsShares)
                    .padding(.horizontal, -RoomTokens.Space.row)
            } else if hint && !state.waitsInTrash {
                Text("Tick a place to add it here.")
                    .font(RoomTokens.Typography.body)
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        if state.waitsInTrash { trash }
        if state.line != nil || !state.help.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if let line = state.line { strong(line).padding(.bottom, RoomTokens.Space.tight / 2) }
                ForEach(state.help, id: \.identifier) { link($0) }
            }
        }
    }

    private var showsShares: Bool { if case .chosen = state.middle { true } else { false } }

    private func strong(_ text: String) -> some View {
        Text(text).font(RoomTokens.Typography.bodyStrong.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func link(_ help: RoomCleanUpPanelState.Help) -> some View {
        if help == .cloud {
            RoomCloudLink(search: cloud, title: help.title(), identifier: help.identifier).fontWeight(.medium)
        } else {
            Button(help.title()) { act.help(help) }
                .roomLink(accent)
                .fontWeight(.medium)
                .help(tip(help))
                .accessibilityIdentifier(help.identifier)
        }
    }

    private func tip(_ help: RoomCleanUpPanelState.Help) -> String {
        guard case .share = help, let sharePlace else { return "" }
        return "Identical copies in \(sharePlace) can share storage and stay separate files. Nothing goes to Trash. You confirm first."
    }

    private var trash: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            Text("Empty Trash to get it back").font(RoomTokens.Typography.bodyStrong.weight(.semibold))
            if let line = state.trashLine {
                Text(line).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if state.opensTrash {
                    Button("Open Trash", action: act.openTrash).roomQuiet()
                        .accessibilityIdentifier("RoomCleanUpOpenTrash")
                    Spacer(minLength: RoomTokens.Space.row)
                }
                Button("Put Back", action: act.putBack)
                    .roomLink(accent)
                    .fontWeight(.medium)
                    .disabled(isBusy || hide.isOn)
                    .help(hide.isOn ? "Show sizes to put things back." : "")
                    .accessibilityIdentifier("RoomCleanUpPutBack")
            }
            .padding(.top, RoomTokens.Space.tight)
        }
    }

    // MARK: Pick for me

    private var pickRow: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            if let keepDependencies {
                Toggle("Keep dependencies", isOn: keepDependencies)
                    .toggleStyle(.checkbox)
                    .font(RoomTokens.Typography.caption)
                    .help("Skip downloads and folders that may contain packages.")
                    .accessibilityIdentifier("RoomCleanUpKeepDependencies")
            }
            HStack {
                Button("Pick for me") {
                    follow()
                    act.pick()
                }
                .roomQuiet()
                .disabled(state.pick != .ready || isPicking || isBusy)
                .help(pickTip)
                .accessibilityHint(pickTip)
                .accessibilityIdentifier("RoomCleanUpPick")
                Spacer(minLength: RoomTokens.Space.row)
                if state.pick == .undo {
                    Button("Undo", action: act.undo)
                        .roomLink(accent)
                        .help("Unticks what Room just picked.")
                        .accessibilityIdentifier("RoomCleanUpUndoPick")
                } else {
                    Button("Clear", action: clear)
                        .roomLink(accent)
                        .help("Forgets the amount. What’s ticked stays ticked.")
                        .accessibilityIdentifier("RoomCleanUpClearAmount")
                }
            }
            .fontWeight(.medium)
            if state.pick == .noScan {
                Text(RoomCleanUpPanelState.noScanLine)
                    .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
            }
        }
    }

    private var pickTip: String {
        switch state.pick {
        case .ready: "Ticks what Room suggests until there’s enough. You review before anything moves."
        case .undo, .nothingMissing: "There’s nothing to add."
        case .noScan: RoomCleanUpPanelState.noScanLine
        case .nothingLeft: "Room has nothing left to add."
        case .hidden: "Show sizes to let Room pick."
        }
    }
}

private extension RoomCleanUpPanelState.Help {
    var identifier: String {
        switch self {
        case .bigFiles: "RoomCleanUpBigFiles"
        case .share: "RoomCleanUpShare"
        case .cloud: "RoomCleanUpCloud"
        case .trash: "RoomCleanUpWaiting"
        }
    }
}
