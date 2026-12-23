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
    let groups: [RoomFoundGroup]
    var matches: RoomCleanUpSearch.Results?
    /// Old builds and big untouched files, after the caches.
    var others: [RoomCleanUpItem] = []
    var toggle: (RoomCleanUpItem) -> Void = { _ in }
    let tickFound: (RoomFoundRow) -> Void
    /// The day each kept item's keep ends, by item.
    var keptUntil: [String: Date] = [:]
    /// Ticked and unticked here, so their rows don't leave from under the pointer.
    var staying: Set<String> = []
    @Binding var showsAllFiles: Bool
    /// The link to One by one, for the heading of the person's own files.
    var oneByOne: AnyView?
    /// Where this edition ticks what it can't tick here. `inside` opens the folder itself.
    var showOnMap: (URL, _ inside: Bool) -> Void = { _, _ in }

    @Environment(\.roomAccent) private var accent
    @Environment(\.roomMotion) private var motion
    @Environment(\.roomHide) private var hide
    private enum Focus: Hashable {
        case place(String)
        case entry(UUID)
    }

    @FocusState private var focused: Focus?

    private func shown<Row: Identifiable>(_ rows: [Row]) -> [Row] where Row.ID == String {
        guard let matches else { return rows }
        return rows.filter { matches.rows.contains($0.id) }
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

    var body: some View {
        let safe = shown(model.sources.filter(\.isAvailable)).sorted { $0.eligibleBytes > $1.eligibleBytes }
        let recent = shown(model.recentRows)
        let offered = shown(model.offeredRows)
        let inUse = shown(model.inUseRows)
        let others = shown(others)
        let hits = matches?.entries ?? []
        let noSources = safe.isEmpty && recent.isEmpty && offered.isEmpty && inUse.isEmpty
        let noCaches = noSources && hits.isEmpty
        let places = safe.map(\.id) + recent.map(\.id) + offered.map(\.id)
        let keys = places.map(Focus.place) + hits.map { Focus.entry($0.id) }
        VStack(alignment: .leading, spacing: 2) {
            if !safe.isEmpty {
                head("Safe to remove", bytes: RoomCleanUpList.sum(safe.lazy.map(\.eligibleBytes)), hint: "", first: true)
                ForEach(Array(safe.enumerated()), id: \.element.id) { index, source in
                    row(key: source.id, source: source, name: source.name,
                        note: note(source.id, \.isEligible, model.putBack.contains(source.id) && !model.selection.contains(source.id)
                            ? "Not ticked: you put this back before" : source.subtitle),
                        url: source.previewURL, bytes: source.eligibleBytes)
                        .roomEnter(2 + index)
                        .transition(transition(index))
                }
            }
            if !recent.isEmpty {
                head("Used recently", bytes: RoomCleanUpList.sum(recent.lazy.map(\.bytes)), hint: "Optional", first: safe.isEmpty)
                ForEach(recent) { item in
                    row(key: item.id, source: model.sources.first { $0.id == item.sourceID }, name: item.name,
                        note: note(item.sourceID, \.isRecent, item.note), url: item.previewURL, bytes: item.bytes)
                }
            }
            if !offered.isEmpty {
                head("Installed apps’ caches", bytes: RoomCleanUpList.sum(offered.lazy.map(\.bytes)), hint: "unchanged for a month · yours to tick",
                     first: safe.isEmpty && recent.isEmpty)
                ForEach(offered) { item in
                    row(key: item.id, source: model.sources.first { $0.id == item.sourceID }, name: item.name,
                        note: note(item.sourceID, \.isOffered, item.note), url: item.previewURL, bytes: item.bytes)
                }
            }
            if !inUse.isEmpty {
                head(inUseTitle, bytes: RoomCleanUpList.sum(inUse.lazy.map(\.bytes)), hint: inUseHint,
                     first: safe.isEmpty && recent.isEmpty && offered.isEmpty)
                ForEach(inUse) { waitingRow($0) }
            }
            if !hits.isEmpty {
                head("Matching items", bytes: RoomCleanUpList.sum(hits.lazy.map(\.entry.bytes)), hint: "", first: noSources)
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(hits) { hit in entryRow(hit) }
                }
            }
            ForEach([RoomCleanUpItem.Part.builds, .untouched], id: \.self) { part in
                let items = others.filter { $0.part == part }
                if !items.isEmpty {
                    head(part.title, bytes: RoomCleanUpList.bytes(items),
                         hint: items.allSatisfy(\.tickable) ? part == .builds ? "your tools make these again" : "yours to tick" : "",
                         first: noCaches && items.first == others.first, link: part == .untouched ? oneByOne : nil)
                    // Only the person's own files run long. Find shows every match.
                    let drawn = part == .untouched
                        ? RoomCleanUpList.drawn(items, all: showsAllFiles || matches != nil, staying: staying)
                        : (rows: items, hidden: 0)
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(drawn.rows) { otherRow($0) }
                    }
                    if drawn.hidden > 0 {
                        Button("Show \(drawn.hidden) more") { showsAllFiles = true }
                            .roomLink(accent)
                            .font(RoomTokens.Typography.body)
                            .padding(.top, RoomTokens.Space.tight)
                            .accessibilityIdentifier("RoomCleanUpMore")
                    }
                }
            }
            RoomCachesLeft(model: model, first: noCaches && others.isEmpty, groups: groups, filtered: matches != nil,
                           showOnMap: { showOnMap($0, false) }, tick: tickFound,
                           keptUntil: { keptUntil[RoomCleanUpModel.foundID($0.id)] })
        }
        .animation(matches == nil ? motion.animation(RoomTokens.Motion.ui, fallback: RoomTokens.Motion.fade) : nil, value: keys)
        .onKeyPress(.upArrow) { move(-1, keys: keys) }
        .onKeyPress(.downArrow) { move(1, keys: keys) }
    }

    /// What is lost comes first, so a cut-off line still says it.
    private func note(_ sourceID: String, _ matches: (Eligibility) -> Bool, _ rest: String) -> String {
        RoomCachesPlaceWords.note(loss: model.lossLabel(of: sourceID, matches).loss.title, rest: rest, hidden: hide.masksNow)
    }

    private func head(_ title: String, bytes: Int64, hint: String, first: Bool, link: AnyView? = nil) -> some View {
        // A hint about ticking would be false while nothing can be ticked.
        RoomCachesHead(title: title, bytes: bytes, hint: model.canEditSelection ? hint : "", first: first, link: link)
    }

    private func row(key: String, source: RoomSource?, name: String, note: String, url: URL?, bytes: Int64) -> some View {
        let on = model.selection.contains(key)
        let partial = model.partiallySelectedSource(key)
        return Button {
            model.toggleSelection(id: key)
        } label: {
            RoomEvidenceRow(name: name, meta: note, bytes: bytes, barColor: accent.text,
                            dimmed: !on, stacked: true, showsBar: false) {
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
        .focused($focused, equals: .place(key))
        .accessibilityLabel(RoomCachesPlaceWords.label(name, note: note, hidden: hide.masksNow))
        .accessibilityValue("\(hide.masksNow ? "size hidden" : RoomFormat.gb(bytes)), \(on ? (partial ? "partly chosen" : "chosen") : "not chosen")")
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityHint("Toggles this place in the review")
        .roomQuickLook(url, focusedRow: { $focused.wrappedValue == .place(key) }) {
            if let source {
                Button("Show Details…") { inspect(source) }
                Button("Show in Finder") { model.reveal(source: source) }
                if let neverSuggest { Button("Don’t Suggest Again") { neverSuggest(source) } }
            }
        }
    }

    private func entryRow(_ hit: RoomCleanUpSearch.Hit) -> some View {
        let item = hit.entry
        let on = model.isEntrySelected(item.id, sourceID: hit.key)
        let place = hide.masksNow ? "Location hidden" : hit.subtitle
        return Button { model.toggleEntrySelection(id: item.id, sourceID: hit.key) } label: {
            RoomEvidenceRow(name: item.name, meta: place, bytes: item.bytes, barColor: accent.text,
                            dimmed: !on, stacked: true, showsBar: false) {
                HStack(spacing: RoomTokens.Space.row) {
                    RoomTick(on: on)
                    RoomThumbnail(url: item.url, fallback: .doc)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(RoomHoverButtonStyle(cornerRadius: RoomTokens.Radius.row))
        .disabled(!model.canEditSelection)
        .focused($focused, equals: .entry(hit.id))
        .accessibilityLabel(hide.masksNow ? "Item hidden" : "\(item.name), \(place)")
        .accessibilityValue("\(hide.masksNow ? "size hidden" : RoomFormat.gb(item.bytes)), \(on ? "chosen" : "not chosen")")
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityHint("Toggles only this item in the review")
        .accessibilityIdentifier("RoomCleanUpFoundEntry")
        .help(hide.masksNow ? "Location hidden" : item.url.path)
        .roomQuickLook(item.url, focusedRow: { $focused.wrappedValue == .entry(hit.id) }) {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        }
    }

    /// What this edition can't tick here opens on the Disk Map: old builds inside their project, anything else in its folder.
    private func otherRow(_ item: RoomCleanUpItem) -> some View {
        let note = hide.masksNow ? "Details hidden" : item.note
        let url = item.part == .builds ? nil : item.url
        return Button {
            if item.tickable { toggle(item) } else if let url = item.url { showOnMap(url, item.part == .builds) }
        } label: {
            RoomEvidenceRow(name: item.name, meta: note, bytes: item.bytes,
                            barColor: accent.text, dimmed: !item.isTicked, stacked: true, showsBar: false) {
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
        .accessibilityHint(item.tickable ? "Toggles this in the review" : "Shows it on the Disk Map")
        .roomQuickLook(url) { Button("Show in Finder") { reveal(item) } }
    }

    private func reveal(_ item: RoomCleanUpItem) {
        if let url = item.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    /// Not a button: there is nothing to tick until its app is closed.
    private func waitingRow(_ item: RoomCacheRow) -> some View {
        let url = item.previewURL
        return RoomEvidenceRow(name: item.name, meta: hide.masksNow ? "Details hidden" : item.note, bytes: item.bytes, dimmed: true,
                        stacked: true, showsBar: false) {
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

    private func move(_ delta: Int, keys ids: [Focus]) -> KeyPress.Result {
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
    /// Takes the hint's place at the end of the line. The hint then follows the size.
    var link: AnyView?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.inner) {
            words
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            link?.fixedSize()
        }
        .padding(.top, first ? 0 : RoomTokens.Space.group)
        .padding(.bottom, RoomTokens.Space.tight)
        .overlay(alignment: .bottom) { Rectangle().fill(RoomTokens.Surface.line).frame(height: 1) }
    }

    private var words: some View {
        HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.inner) {
            Text(title).font(RoomTokens.Screen2.listName).foregroundStyle(RoomTokens.Ink.graphite)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                RoomMaskable(atLeast ? RoomFormat.lowerBound(RoomFormat.gb(bytes)) : RoomFormat.gb(bytes))
                    .fixedSize()
                if link != nil, !hint.isEmpty {
                    Text(", \(hint)").lineLimit(1).accessibilityLabel(hint)
                }
            }
            .font(RoomTokens.Screen2.listMeta).foregroundStyle(RoomTokens.Ink.secondary)
            Spacer(minLength: link == nil ? RoomTokens.Space.row : 0)
            if link == nil { Text(hint).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.tertiary) }
        }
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
