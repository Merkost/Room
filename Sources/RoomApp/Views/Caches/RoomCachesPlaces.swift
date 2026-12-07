import AppKit
import RoomCore
import SwiftUI

/// A place's quiet line and VoiceOver label. With Hide on only what would be lost is left: the rest can name an app.
nonisolated enum RoomCachesPlaceWords {
    static func note(loss: String, rest: String, hidden: Bool) -> String { hidden ? loss : "\(loss) · \(rest)" }

    static func label(_ name: String, note: String, hidden: Bool) -> String {
        hidden ? "Place, name hidden, \(note)" : "\(name), \(note)"
    }
}

/// Caches' evidence: everything found, grouped by what you can do with it. Safe places are ticked for you,
/// recently used ones and installed apps' caches are yours to tick, places whose app is open wait until it is
/// closed, and the folders Room leaves alone come last.
struct RoomCachesPlaces: View {
    let model: RoomViewModel
    let inspect: (RoomSource) -> Void
    var neverSuggest: ((RoomSource) -> Void)?
    var folderTrash: RoomFolderTrashModel? = nil
    /// Old builds and big untouched files, after the caches.
    var others: [RoomCleanUpItem] = []
    var toggle: (RoomCleanUpItem) -> Void = { _ in }
    var sortThrough: (() -> Void)? = nil

    @Environment(\.roomAccent) private var accent
    @Environment(\.roomMotion) private var motion
    @Environment(\.roomHide) private var hide
    @FocusState private var focused: String?

    private var safe: [RoomSource] {
        model.sources.filter(\.isAvailable).sorted { $0.eligibleBytes > $1.eligibleBytes }
    }

    private var inUseTitle: String {
        #if ROOM_APP_STORE
        "Can’t tick here"
        #else
        "Open right now"
        #endif
    }

    private var inUseHint: String {
        #if ROOM_APP_STORE
        "this version can’t see running apps"
        #else
        "quit the app to tick"
        #endif
    }

    private var keys: [String] { safe.map(\.id) + model.recentRows.map(\.id) + model.offeredRows.map(\.id) }

    var body: some View {
        let safe = safe
        VStack(alignment: .leading, spacing: 2) {
            if !safe.isEmpty {
                head("Safe to remove", bytes: safe.reduce(0) { $0 + $1.eligibleBytes }, hint: "ticked for you", first: true)
                ForEach(Array(safe.enumerated()), id: \.element.id) { index, source in
                    row(key: source.id, source: source, name: source.name,
                        note: note(source.id, \.isEligible, model.putBack.contains(source.id) && !model.selection.contains(source.id)
                            ? "Not ticked: you put this back before" : source.subtitle),
                        path: source.path, bytes: source.eligibleBytes)
                        .roomEnter(2 + index)
                        .transition(transition(index))
                }
            }
            if !model.recentRows.isEmpty {
                head("Used recently", bytes: model.recentBytes, hint: "tick if you want them gone", first: safe.isEmpty)
                ForEach(model.recentRows) { item in
                    row(key: item.id, source: model.sources.first { $0.id == item.sourceID }, name: item.name,
                        note: note(item.sourceID, \.isRecent, item.note), path: item.path, bytes: item.bytes)
                }
            }
            if !model.offeredRows.isEmpty {
                head("Installed apps’ caches", bytes: model.offeredBytes, hint: "unchanged for a month · yours to tick",
                     first: safe.isEmpty && model.recentRows.isEmpty)
                ForEach(model.offeredRows) { item in
                    row(key: item.id, source: model.sources.first { $0.id == item.sourceID }, name: item.name,
                        note: note(item.sourceID, \.isOffered, item.note), path: item.path, bytes: item.bytes)
                }
            }
            if !model.inUseRows.isEmpty {
                head(inUseTitle, bytes: model.inUseRows.reduce(0) { $0 + $1.bytes }, hint: inUseHint,
                     first: safe.isEmpty && model.recentRows.isEmpty && model.offeredRows.isEmpty)
                ForEach(model.inUseRows) { waitingRow($0) }
            }
            let noCaches = safe.isEmpty && model.recentRows.isEmpty && model.offeredRows.isEmpty && model.inUseRows.isEmpty
            ForEach([RoomCleanUpItem.Part.builds, .untouched], id: \.self) { part in
                let items = others.filter { $0.part == part }
                let sort = part == .untouched ? sortThrough : nil
                if !items.isEmpty || sort != nil {
                    HStack(alignment: .lastTextBaseline) {
                        if items.isEmpty {
                            RoomGroupLabel(text: part.title)
                        } else {
                            head(part.title, bytes: RoomCleanUpList.bytes(items),
                                 hint: items.allSatisfy(\.tickable) ? part == .builds ? "your tools make these again" : "yours to tick" : "",
                                 first: noCaches && items.first == others.first)
                        }
                        if let sort {
                            Spacer()
                            Button("Sort one by one", action: sort).roomLink(accent)
                                .accessibilityIdentifier("RoomCleanUpSort")
                        }
                    }
                    ForEach(items) { otherRow($0) }
                }
            }
            RoomCachesLeft(model: model, first: noCaches && others.isEmpty, folderTrash: folderTrash)
        }
        .animation(motion.animation(RoomTokens.Motion.ui, fallback: RoomTokens.Motion.fade), value: keys)
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.downArrow) { move(1) }
    }

    /// What is lost comes first, so a cut-off line still says it.
    private func note(_ sourceID: String, _ matches: (Eligibility) -> Bool, _ rest: String) -> String {
        RoomCachesPlaceWords.note(loss: model.lossLabel(of: sourceID, matches).loss.title, rest: rest, hidden: hide.masksNow)
    }

    private func head(_ title: String, bytes: Int64, hint: String, first: Bool) -> some View {
        // A hint about ticking would be false while nothing can be ticked.
        RoomCachesHead(title: title, bytes: bytes, hint: model.canEditSelection ? hint : "", first: first)
    }

    private func row(key: String, source: RoomSource?, name: String, note: String, path: String, bytes: Int64) -> some View {
        let on = model.selection.contains(key)
        let partial = model.partiallySelectedSource(key)
        let url = URL(filePath: path, directoryHint: .notDirectory)
        return Button {
            model.toggleSelection(id: key)
        } label: {
            RoomEvidenceRow(name: name, meta: note, bytes: bytes, barColor: accent.text,
                            dimmed: !on, nameColumn: RoomTokens.Screen2.listNameColumnLoss) {
                HStack(spacing: RoomTokens.Space.row) {
                    RoomTick(on: on, partial: partial)
                    RoomThumbnail(url: url, fallback: .box)
                }
            }
            .padding(.horizontal, RoomTokens.Space.row)
            .contentShape(Rectangle())
        }
        .buttonStyle(RoomHoverButtonStyle(cornerRadius: RoomTokens.Radius.row))
        .padding(.horizontal, -RoomTokens.Space.row)
        .disabled(!model.canEditSelection)
        .focused($focused, equals: key)
        .accessibilityLabel(RoomCachesPlaceWords.label(name, note: note, hidden: hide.masksNow))
        .accessibilityValue("\(hide.masksNow ? "size hidden" : RoomFormat.gb(bytes)), \(on ? (partial ? "partly chosen" : "chosen") : "not chosen")")
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityHint("Toggles this place in the review")
        .roomQuickLook(url) {
            if let source {
                Button("Show Details…") { inspect(source) }
                Button("Show in Finder") { model.reveal(source: source) }
                if let neverSuggest { Button("Don’t Suggest Again") { neverSuggest(source) } }
            }
        }
    }

    /// Where this edition can't move it, pressing the row shows it in Finder.
    private func otherRow(_ item: RoomCleanUpItem) -> some View {
        let note = hide.masksNow ? "Details hidden" : item.note
        let url = item.part == .builds ? nil : item.url
        return Button {
            if item.tickable { toggle(item) } else { reveal(item) }
        } label: {
            RoomEvidenceRow(name: item.name, meta: note, bytes: item.bytes,
                            barColor: accent.text, dimmed: !item.isTicked, nameColumn: RoomTokens.Screen2.listNameColumnLoss) {
                HStack(spacing: RoomTokens.Space.row) {
                    if item.tickable { RoomTick(on: item.isTicked) }
                    RoomThumbnail(url: url, fallback: item.part == .builds || item.url?.hasDirectoryPath == true ? .folder : .doc)
                }
            }
            .padding(.horizontal, RoomTokens.Space.row)
            .contentShape(Rectangle())
        }
        .buttonStyle(RoomHoverButtonStyle(cornerRadius: RoomTokens.Radius.row))
        .padding(.horizontal, -RoomTokens.Space.row)
        .disabled(item.tickable && !model.canEditSelection)
        .accessibilityLabel(RoomCachesPlaceWords.label(item.name, note: note, hidden: hide.masksNow))
        .accessibilityValue("\(hide.masksNow ? "size hidden" : RoomFormat.gb(item.bytes)), \(item.isTicked ? "chosen" : "not chosen")")
        .accessibilityAddTraits(item.isTicked ? [.isSelected] : [])
        .accessibilityHint(item.tickable ? "Toggles this in the review" : "Shows it in Finder")
        .roomQuickLook(url) { Button("Show in Finder") { reveal(item) } }
    }

    private func reveal(_ item: RoomCleanUpItem) {
        if let url = item.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    /// Not a button: there is nothing to tick until its app is closed.
    private func waitingRow(_ item: RoomCacheRow) -> some View {
        let url = URL(filePath: item.path, directoryHint: .notDirectory)
        return RoomEvidenceRow(name: item.name, meta: hide.masksNow ? "Details hidden" : item.note, bytes: item.bytes, dimmed: true,
                        nameColumn: RoomTokens.Screen2.listNameColumnLoss) {
            HStack(spacing: RoomTokens.Space.row) {
                Circle()
                    .strokeBorder(RoomTokens.Ink.tertiary, style: StrokeStyle(lineWidth: 1.5, dash: [2.5, 2.5]))
                    .frame(width: RoomTokens.Screen2.tick, height: RoomTokens.Screen2.tick)
                    .accessibilityHidden(true)
                RoomThumbnail(url: url, fallback: .box)
            }
        }
        .roomQuickLook(url, focusRow: true) {
            if let source = model.sources.first(where: { $0.id == item.sourceID }) {
                Button("Show Details…") { inspect(source) }
                Button("Show in Finder") { model.reveal(source: source) }
            }
        }
    }

    private func transition(_ index: Int) -> AnyTransition {
        guard !hide.masksNow, motion.isFull else { return .opacity }
        return .asymmetric(
            insertion: .offset(y: 8).combined(with: .opacity)
                .animation(RoomTokens.Motion.ui.delay(RoomDS.Motion.stagger(index))),
            removal: .opacity)
    }

    private func move(_ delta: Int) -> KeyPress.Result {
        let ids = keys
        guard !ids.isEmpty else { return .ignored }
        let current = focused.flatMap { ids.firstIndex(of: $0) } ?? (delta > 0 ? -1 : ids.count)
        focused = ids[min(ids.count - 1, max(0, current + delta))]
        return .handled
    }
}

/// A group's title, what it adds up to and what you can do with it.
struct RoomCachesHead: View {
    let title: String
    let bytes: Int64
    var atLeast = false
    let hint: String
    let first: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.inner) {
            Text(title).font(RoomTokens.Screen2.listName).foregroundStyle(RoomTokens.Ink.graphite)
            RoomMaskable(atLeast ? RoomFormat.lowerBound(RoomFormat.gb(bytes)) : RoomFormat.gb(bytes))
                .font(RoomTokens.Screen2.listMeta).foregroundStyle(RoomTokens.Ink.secondary)
            Spacer(minLength: RoomTokens.Space.row)
            Text(hint).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.tertiary)
        }
        .padding(.top, first ? 0 : RoomTokens.Space.group)
        .padding(.bottom, RoomTokens.Space.tight)
        .overlay(alignment: .bottom) { Rectangle().fill(RoomTokens.Surface.line).frame(height: 1) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The round tick: filled accent with a check when chosen, an empty ring when not, a dash when partly chosen.
struct RoomTick: View {
    let on: Bool
    var partial = false
    var size = RoomTokens.Screen2.tick
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomMotion) private var motion

    var body: some View {
        ZStack {
            Circle().fill(on ? accent.text : Color.clear)
            Circle().strokeBorder(on ? Color.clear : RoomTokens.Ink.tertiary, lineWidth: 1.5)
            if partial {
                Capsule().fill(RoomTokens.Surface.canvas).frame(width: size * 0.45, height: 2)
            } else {
                RoomTickMark()
                    .trim(from: 0, to: on ? 1 : 0)
                    .stroke(RoomTokens.Surface.canvas,
                            style: StrokeStyle(lineWidth: RoomTokens.Screen2.tickStroke, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: size, height: size)
        // An empty ring is hollow: without this only its outline takes a click.
        .contentShape(Circle())
        .animation(motion.animation(RoomTokens.Motion.quick, fallback: nil), value: on)
        .accessibilityHidden(true)
    }
}

/// The tick's check in its 18 x 18 box (mockup `M5.2 9.4l2.6 2.6L12.8 6.6`).
nonisolated struct RoomTickMark: Shape {
    func path(in rect: CGRect) -> Path {
        let s = rect.width / 18
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 5.2 * s, y: rect.minY + 9.4 * s))
        path.addLine(to: CGPoint(x: rect.minX + 7.8 * s, y: rect.minY + 12 * s))
        path.addLine(to: CGPoint(x: rect.minX + 12.8 * s, y: rect.minY + 6.6 * s))
        return path
    }
}
