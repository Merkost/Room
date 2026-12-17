import RoomCore
import SwiftUI

struct RoomCompareOverlay: View {
    let references: [(earlier: RoomTreeNode, date: Date)]
    let current: RoomTreeNode
    let currentDate: Date
    let hidden: Bool
    let open: (String) -> Void
    let close: () -> Void
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomMotion) private var motion
    @State private var selected: Date?
    @State private var divider = RoomCompareDivider()
    @FocusState private var focused: Bool

    var body: some View {
        if let reference = references.first(where: { $0.date == selected }) ?? references.first {
            comparison(reference.earlier, on: reference.date)
        }
    }

    private func comparison(_ earlier: RoomTreeNode, on earlierDate: Date) -> some View {
        VStack(spacing: RoomTokens.Space.row) {
            HStack {
                if references.count > 1 && !hidden {
                    Menu(tag(dateLabel(earlierDate), bytes: earlier.allocatedBytes)) {
                        ForEach(references, id: \.date) { source in
                            Button(dateLabel(source.date)) { selected = source.date }
                        }
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .accessibilityHint("Choose an earlier scan")
                } else {
                    Text(tag(dateLabel(earlierDate), bytes: earlier.allocatedBytes))
                }
                Spacer()
                Text(tag(dateLabel(currentDate), bytes: current.allocatedBytes))
                Button("Done", action: close).buttonStyle(.borderless)
            }
            .font(RoomTokens.Typography.caption)
            GeometryReader { geometry in
                let width = geometry.size.width
                let x = width * divider.position / 100
                let stroke = RoomTokens.Map.focusStroke
                ZStack(alignment: .leading) {
                    RoomMapCanvas(level: current, selection: nil, hidden: hidden, interactive: false)
                        .mask(alignment: .trailing) { Rectangle().frame(width: max(0, width - x)) }
                    RoomMapCanvas(level: earlier, selection: nil, hidden: hidden, interactive: false)
                        .mask(alignment: .leading) { Rectangle().frame(width: max(0, x)) }
                    Rectangle()
                        .fill(accent.text)
                        .frame(width: stroke)
                        .offset(x: min(max(0, x - stroke / 2), max(0, width - stroke)))
                    Image(systemName: "chevron.left.chevron.right")
                        .font(RoomTokens.Typography.micro)
                        .foregroundStyle(RoomTokens.Ink.graphite)
                        .frame(width: 26, height: 26)
                        .background(RoomTokens.Surface.group, in: Circle())
                        .overlay { Circle().strokeBorder(focused ? accent.text : RoomTokens.Surface.line2) }
                        .offset(x: min(max(0, x - 13), max(0, width - 26)))
                }
                .accessibilityHidden(true)
                .allowsHitTesting(false)
                .overlay {
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .gesture(dividerGesture(width: width))
                }
            }
            .focusable()
            .focused($focused)
            .onKeyPress(.leftArrow) { key(.left) }
            .onKeyPress(.rightArrow) { key(.right) }
            .onKeyPress(.home) { key(.home) }
            .onKeyPress(.end) { key(.end) }
            .onKeyPress(.escape) { close(); return .handled }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Compare scan dates")
            .accessibilityValue((divider.position / 100).formatted(.percent.precision(.fractionLength(0))))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: _ = key(.right)
                case .decrement: _ = key(.left)
                @unknown default: break
                }
            }
            if !hidden {
                let paths = Dictionary(uniqueKeysWithValues: current.children.map { ($0.name, $0.relativePath) })
                let rows = RoomCompare.rows(then: earlier, now: current)
                if !rows.isEmpty {
                    ScrollView {
                        LazyVStack(spacing: RoomTokens.Space.tight) {
                            ForEach(rows, id: \.name) { row in
                                change(row, path: paths[row.name], on: earlierDate)
                            }
                        }
                    }
                    .frame(maxHeight: 98)
                }
            }
        }
    }

    private func change(_ row: RoomCompare.Row, path: String?, on date: Date) -> some View {
        Button {
            if let path { open(path) }
        } label: {
            HStack(spacing: RoomTokens.Space.inner) {
                Text(row.name).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(row.then.map(RoomFormat.gb) ?? "not listed")
                Image(systemName: "arrow.right")
                Text(row.now.map(RoomFormat.gb) ?? "not listed")
                if row.then != nil && row.now != nil && row.change != 0 {
                    Text((row.change > 0 ? "+" : "−") + RoomFormat.gb(abs(row.change))).foregroundStyle(accent.text)
                }
                Image(systemName: "chevron.right").opacity(path == nil ? 0 : 1)
            }
            .font(RoomTokens.Typography.caption)
            .monospacedDigit()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(path == nil)
        .accessibilityLabel(RoomCompare.readout(row, thenLabel: dateLabel(date),
            currentLabel: dateLabel(currentDate), format: RoomFormat.gb))
    }

    private func dateLabel(_ date: Date) -> String {
        let sameDay = references.contains { Calendar.current.isDate($0.date, inSameDayAs: currentDate) }
        return date.formatted(date: .abbreviated, time: sameDay ? .shortened : .omitted)
    }

    private func dividerGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                guard width > 0 else { return }
                focused = true
                roomWithoutMotion { _ = divider.drag(toPercent: value.location.x / width * 100) }
            }
            .onEnded { value in
                guard width > 0 else { return }
                var next = divider
                next.reduceMotion = !motion.isFull
                _ = next.drag(toPercent: value.location.x / width * 100)
                let move = next.release(velocityPtPerMS: value.velocity.width / 1_000)
                apply(next, move: move)
            }
            .exclusively(before: SpatialTapGesture().onEnded { value in
                guard width > 0 else { return }
                focused = true
                var next = divider
                next.reduceMotion = !motion.isFull
                let move = next.press(atPercent: value.location.x / width * 100)
                apply(next, move: move)
            })
    }

    private func apply(_ next: RoomCompareDivider, move: RoomCompareDivider.Move) {
        switch move {
        case .instant: roomWithoutMotion { divider = next }
        case .jump120: withAnimation(RoomTokens.Motion.quick) { divider = next }
        case .glide360: withAnimation(RoomTokens.Motion.page) { divider = next }
        }
    }

    private func key(_ key: RoomCompareDivider.Key) -> KeyPress.Result {
        roomWithoutMotion { _ = divider.key(key) }
        return .handled
    }

    private func tag(_ name: String, bytes: Int64) -> String {
        hidden ? "•••" : "\(name) · \(RoomFormat.gb(bytes))"
    }
}
