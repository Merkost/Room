import RoomCore
import SwiftUI

struct RoomSortPile: View {
    let session: RoomSortSession
    let compact: Bool
    let isReady: Bool
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RoomTokens.Screen2.planRadius)
        let items = session.pile
        Group {
            if compact {
                HStack(alignment: .center, spacing: RoomTokens.Space.group) {
                    amount
                    VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                        counts(items.count)
                        dots(items).frame(height: RoomTokens.Sort.compactDotHeight)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
                    amount
                    counts(items.count)
                    dots(items).frame(minHeight: RoomTokens.Sort.dotHeight)
                }
            }
        }
        .padding(RoomTokens.Sort.pilePadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: compact ? .leading : .topLeading)
        .background { shape.strokeBorder(RoomTokens.Ink.tertiary, style: StrokeStyle(lineWidth: 1, dash: RoomTokens.CleanUp.dash)) }
        .accessibilityElement(children: .combine)
    }

    private var amount: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            Text("To Trash").font(RoomTokens.Typography.bodyStrong).foregroundStyle(RoomTokens.Ink.graphite)
            if session.pileBytes > 0 {
                RoomMaskable(RoomFormat.gb(session.pileBytes))
                    .font(RoomTokens.Typography.hero)
                    .tracking(RoomTokens.Typography.heroTracking)
                    .foregroundStyle(RoomTokens.Ink.graphite)
                    .lineLimit(1)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func counts(_ count: Int) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            if count > 0 {
                Text(count == 1 ? "1 thing" : "\(count) things")
                    .font(RoomTokens.Typography.body)
                    .foregroundStyle(RoomTokens.Ink.secondary)
            } else {
                Text("Nothing in this pile")
                    .font(RoomTokens.Typography.body)
                    .foregroundStyle(RoomTokens.Ink.secondary)
            }
            if isReady {
                HStack(spacing: RoomTokens.Space.inner) {
                    Text("Kept \(session.kept.count)")
                    Text("·").accessibilityHidden(true)
                    Text("Later \(session.later.count)")
                }
                .font(RoomTokens.Typography.caption)
                .foregroundStyle(RoomTokens.Ink.secondary)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.top, RoomTokens.Space.tight)
            }
            if !compact, session.current != nil {
                let failed = session.pile.filter { session.failures[$0.id] != nil }.count
                if failed > 0 {
                    Text(failed == 1 ? "1 item didn’t move" : "\(failed) items didn’t move")
                        .font(RoomTokens.Typography.caption)
                        .foregroundStyle(RoomTokens.Ink.secondary)
                }
            }
        }
    }

    private func dots(_ items: [RoomSortItem]) -> some View {
        Canvas { context, size in
            let pitch = RoomTokens.Sort.dotPitch
            let dot = RoomTokens.Sort.dotDiameter
            guard size.width >= dot + 2, size.height >= dot + 2 else { return }
            let columns = 1 + Int((size.width - dot - 2) / pitch)
            let rows = 1 + Int((size.height - dot - 2) / pitch)
            let capacity = columns * rows
            for index in 0..<capacity {
                let rect = CGRect(x: CGFloat(index % columns) * pitch + 1,
                                  y: CGFloat(index / columns) * pitch + 1,
                                  width: dot, height: dot)
                let point = Path(ellipseIn: rect)
                if index < items.count {
                    let item = items[index * max(capacity, items.count) / capacity]
                    let color = hide.masksNow ? accent.text : (RoomTokens.Kind(rawValue: item.kind.rawValue) ?? .system).mark
                    context.fill(point, with: .color(color))
                } else {
                    context.stroke(point, with: .color(RoomTokens.Surface.line2))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
