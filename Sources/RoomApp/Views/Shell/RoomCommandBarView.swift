import RoomCore
import SwiftUI

/// Go to (⌘K, or K in the sidebar): a glass bar over a quiet scrim. Type, arrow, Return; Escape closes.
struct RoomCommandBarView: View {
    let items: [RoomCommandBar.Item]
    let close: () -> Void
    /// Runs an item; `keyboard` is true for Return (keyboard actions never animate).
    let run: (RoomCommandBar.Item, Bool) -> Void
    /// Opened by the pointer: the glass arrives (mockup `.pal`); from the keyboard it is simply there.
    var animated = true

    /// The home scan, searched by name. Nil where there is none, or while names are hidden.
    var home: RoomTreeNode?
    var root: URL?

    @State var bar = RoomCommandBar()
    @State private var arrived = false
    @Environment(\.roomMotion) private var motion
    @FocusState private var fieldFocused: Bool
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide

    var body: some View {
        let results = bar.results(in: items, home: home, root: root, hide: hide)
        ZStack(alignment: .top) {
            RoomTokens.Surface.scrim
                .ignoresSafeArea()
                .onTapGesture(perform: close)
                .accessibilityHidden(true)
            panel(results)
        }
        .onChange(of: results.count) { _, count in announce(count) }
        .onAppear(perform: arrive)
    }

    // Kept apart from `body` so the type checker gets small expressions.
    private func panel(_ results: [RoomCommandBar.Item]) -> some View {
        let shown = arrived || !motion.isFull
        return fields(results)
            .padding(8)
            .frame(width: RoomTokens.Screen2.commandWidth)
            .background(RoomTokens.Surface.sheetGlass, in: RoundedRectangle(cornerRadius: RoomTokens.Screen2.commandRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: RoomTokens.Screen2.commandRadius, style: .continuous)
                .strokeBorder(RoomTokens.Surface.line, lineWidth: 0.5))
            .shadow(color: RoomTokens.Surface.panelShadow, radius: 30, y: 30)
            .offset(y: shown ? 0 : -10)
            .scaleEffect(shown ? 1 : 0.96, anchor: UnitPoint(x: 0.12, y: 0))
            .opacity(arrived ? 1 : 0)
            .padding(.top, RoomTokens.Screen2.commandTop)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityLabel("Go to")
    }

    private func fields(_ results: [RoomCommandBar.Item]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField(home == nil ? "Go to a place, or do something" : "Go to a place, or find a file", text: Binding(get: { bar.query }, set: { bar.type($0) }))
                .textFieldStyle(.plain)
                .font(RoomTokens.Screen2.commandField)
                .padding(.horizontal, RoomTokens.Space.row)
                .frame(height: 40)
                .focused($fieldFocused)
                .onKeyPress(.downArrow) { step(1, in: results); return .handled }
                .onKeyPress(.upArrow) { step(-1, in: results); return .handled }
                .onKeyPress(.escape) { close(); return .handled }
                .onSubmit { if let item = bar.chosen(in: results) { run(item, true) } }
                .accessibilityLabel("Go to")
                .accessibilityHint("Type a place or an action, then press Return")
            Rectangle().fill(RoomTokens.Surface.line).frame(height: 0.5)
            if results.isEmpty {
                Text("Nothing by that name")
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .padding(.horizontal, RoomTokens.Space.row)
                    .padding(.vertical, 14)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                            row(item, highlighted: index == bar.highlight)
                                .onHover { if $0 { bar.point(at: index, count: results.count) } }
                                .onTapGesture { run(item, false) }
                        }
                    }
                    .padding(.top, 6)
                }
                .frame(maxHeight: RoomTokens.Screen2.commandListMax)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func announce(_ count: Int) {
        let words = count == 0 ? "Nothing by that name" : count == 1 ? "1 result" : "\(count) results"
        AccessibilityNotification.Announcement(words).post()
    }

    private func arrive() {
        fieldFocused = true
        guard animated else { arrived = true; return }
        withAnimation(motion.animation(RoomTokens.Motion.glass, fallback: RoomTokens.Motion.fade)) { arrived = true }
    }

    /// The highlight is only visual while focus stays in the field, so say which row it is on.
    private func step(_ delta: Int, in results: [RoomCommandBar.Item]) {
        bar.move(delta, count: results.count)
        guard results.indices.contains(bar.highlight) else { return }
        let item = results[bar.highlight]
        AccessibilityNotification.Announcement([item.title, item.place].compactMap { $0 }.joined(separator: ", ")).post()
    }

    private func row(_ item: RoomCommandBar.Item, highlighted: Bool) -> some View {
        HStack(spacing: RoomTokens.Space.row) {
            if let url = item.url {
                RoomThingIcon(path: url.path, fallback: item.glyph, size: RoomTokens.Screen2.commandIcon)
            } else {
                RoomGlyphView(glyph: item.glyph).foregroundStyle(highlighted ? accent.text : RoomTokens.Ink.secondary)
            }
            Text(item.title).foregroundStyle(RoomTokens.Ink.graphite).lineLimit(1).truncationMode(.middle).layoutPriority(1)
            if let place = item.place {
                Text(place).font(RoomTokens.Screen2.listMeta).foregroundStyle(RoomTokens.Ink.secondary).lineLimit(1)
            }
            Spacer(minLength: RoomTokens.Space.row)
            RoomPlaceValueView(value: item.value)
        }
        .padding(.horizontal, RoomTokens.Space.row)
        .frame(height: RoomTokens.Screen2.commandRow)
        .background {
            if highlighted {
                RoundedRectangle(cornerRadius: RoomTokens.Radius.row)
                    .fill(RoomTokens.Surface.pill)
                    .overlay(RoundedRectangle(cornerRadius: RoomTokens.Radius.row).strokeBorder(RoomTokens.Surface.line, lineWidth: 0.5))
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
        .accessibilityValue([RoomDock.spokenValue(item.value, hidden: hide.masksNow), item.place ?? ""]
            .filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(highlighted ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction { run(item, false) }
    }
}
