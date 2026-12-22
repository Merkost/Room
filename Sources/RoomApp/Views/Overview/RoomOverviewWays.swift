import RoomCore
import SwiftUI

/// The three ways to get space back, each with its dots.
struct RoomOverviewWays: View {
    struct Way: Identifiable, Equatable {
        let part: RoomCleanUpItem.Part
        let bytes: Int64
        /// Its dots by kind, in the colours the plan above uses.
        let dots: [StorageKind: Int]
        var id: String { part.rawValue }
    }

    let ways: [Way]
    let open: (RoomCleanUpItem.Part) -> Void
    var hasOneByOne = false
    @Environment(\.roomHide) private var hide

    static func ways(_ items: [RoomCleanUpItem], dots: (Int64) -> Int) -> [Way] {
        RoomCleanUpItem.Part.allCases.compactMap { part in
            let items = items.filter { $0.part == part }
            let bytes = RoomCleanUpList.bytes(items)
            return bytes > 0 ? Way(part: part, bytes: bytes, dots: Dictionary(grouping: items, by: \.kind)
                .mapValues { dots(RoomCleanUpList.bytes($0)) }) : nil
        }
    }

    func hint(_ part: RoomCleanUpItem.Part) -> String {
        part == .untouched && hasOneByOne ? "Opens One by one in Clean Up" : "Opens Clean Up"
    }

    private func colors(_ way: Way) -> [Color] {
        StorageKind.allCases.flatMap { kind in
            let count = way.dots[kind].map { hide.masksNow ? 12 / way.dots.count : $0 } ?? 0
            return Array(repeating: (RoomTokens.Kind(rawValue: kind.rawValue) ?? .system).mark, count: count)
        }
    }

    var body: some View {
        HStack(spacing: RoomTokens.Screen2.planGap) {
            ForEach(ways) { way in
                Button { open(way.part) } label: {
                    HStack(spacing: RoomTokens.Space.inner) {
                        RoomDotCluster(colors: colors(way))
                        VStack(alignment: .leading, spacing: 0) {
                            RoomMaskable(RoomFormat.gb(way.bytes)).font(RoomTokens.Screen2.figure)
                                .foregroundStyle(RoomTokens.Ink.graphite)
                            Text(way.part.title).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, RoomTokens.Screen2.planPad)
                    .frame(height: RoomTokens.CleanUp.wayHeight)
                    .background(RoomTokens.Surface.tile, in: RoundedRectangle(cornerRadius: RoomTokens.Screen2.planRadius))
                    .contentShape(Rectangle())
                }
                .buttonStyle(RoomHoverButtonStyle(cornerRadius: RoomTokens.Screen2.planRadius))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(way.part.title)
                .accessibilityValue(hide.masksNow ? "size hidden" : RoomFormat.gb(way.bytes))
                .accessibilityHint(hint(way.part))
                .accessibilityAddTraits(.isButton)
            }
        }
    }
}

/// An amount as a round cluster of dots.
struct RoomDotCluster: View {
    let colors: [Color]

    var body: some View {
        Canvas { context, size in
            let shown = max(1, min(colors.count, 60))
            let radius = min(RoomTokens.CleanUp.wayDot / 2, size.width / 2 / (1.4 * CGFloat(shown).squareRoot() + 1))
            let metrics = RoomCleanUpStage.Metrics(dot: radius / 0.86)
            let dots = RoomCleanUpStage.spiral(shown, at: CGPoint(x: size.width / 2, y: size.height / 2), metrics: metrics)
            for (index, dot) in dots.enumerated() where !colors.isEmpty {
                let color = colors[index * colors.count / shown]
                context.fill(Path(ellipseIn: CGRect(x: dot.x - dot.radius, y: dot.y - dot.radius, width: dot.radius * 2,
                                                    height: dot.radius * 2)), with: .color(color))
            }
        }
        .frame(width: RoomTokens.CleanUp.wayGlyph, height: RoomTokens.CleanUp.wayGlyph)
        .accessibilityHidden(true)
    }
}
