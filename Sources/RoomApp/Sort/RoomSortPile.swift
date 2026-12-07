import RoomCore
import SwiftUI

nonisolated struct RoomSortPileScale {
    struct Band {
        let kind: StorageKind
        let start: Double
        let end: Double
    }

    static let capacity = 120
    let bytesPerDot: Int64
    let dotCount: Int
    let bands: [Band]

    init(totalBytes: Int64, pile: [RoomSortItem]) {
        let capacity = Int64(Self.capacity)
        let unit = max(1, totalBytes / capacity + (totalBytes % capacity == 0 ? 0 : 1))
        bytesPerDot = unit
        dotCount = Int(totalBytes / unit + (totalBytes % unit == 0 ? 0 : 1))
        var bytes: Int64 = 0
        bands = pile.map { item in
            let start = Double(bytes) / Double(unit)
            bytes += item.bytes
            return Band(kind: item.kind, start: start, end: Double(bytes) / Double(unit))
        }
    }
}

struct RoomSortPile: View {
    let session: RoomSortSession
    let compact: Bool
    let isReady: Bool
    @Environment(\.roomHide) private var hide

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RoomTokens.Screen2.planRadius)
        let items = isReady ? session.pile : []
        let scale = RoomSortPileScale(totalBytes: isReady ? session.totalBytes : 0, pile: items)
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            Group {
                if compact {
                    HStack(alignment: .center, spacing: RoomTokens.Space.group) {
                        amount
                        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                            counts(items.count)
                            dots(scale).frame(height: RoomTokens.Sort.compactDotHeight)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
                        amount
                        counts(items.count)
                        dots(scale).frame(minHeight: RoomTokens.Sort.dotHeight)
                    }
                }
            }
            .padding(.horizontal, RoomTokens.Sort.pilePadding)
            .padding(.vertical, compact ? RoomTokens.Space.row : RoomTokens.Sort.pilePadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: compact ? .leading : .topLeading)
            .background { shape.strokeBorder(RoomTokens.Ink.tertiary, style: StrokeStyle(lineWidth: 1, dash: RoomTokens.CleanUp.dash)) }
            legend(scale)
        }
        .accessibilityElement(children: .combine)
    }

    private var amount: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            Text("To Trash").font(RoomTokens.Typography.bodyStrong).foregroundStyle(RoomTokens.Ink.graphite)
            if isReady, session.pileBytes > 0 {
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
            if !isReady || session.current != nil || !session.startedWithItems {
                Text(count == 0 ? "Nothing in this pile" : count == 1 ? "1 thing" : "\(count) things")
                    .font(RoomTokens.Typography.body)
                    .foregroundStyle(RoomTokens.Ink.secondary)
            }
            if isReady, session.current != nil {
                HStack(spacing: RoomTokens.Space.inner) {
                    Text("Kept \(session.kept.count)")
                    Text("·").accessibilityHidden(true)
                    Text("Later \(session.later.count)")
                }
                .font(RoomTokens.Typography.caption)
                .foregroundStyle(RoomTokens.Ink.secondary)
                .fixedSize(horizontal: true, vertical: false)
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

    @ViewBuilder private func legend(_ scale: RoomSortPileScale) -> some View {
        if !hide.masksNow, scale.dotCount > 0 {
            let unit = RoomFormat.gb(scale.bytesPerDot)
            Text(String(localized: "plan.unit", defaultValue: "1 dot = about \(unit)"))
                .font(RoomTokens.Typography.caption)
                .foregroundStyle(RoomTokens.Ink.secondary)
        }
    }

    private func dots(_ scale: RoomSortPileScale) -> some View {
        Canvas { context, size in
            let count = hide.masksNow || scale.dotCount == 0 ? RoomSortPileScale.capacity : scale.dotCount
            guard size.width > 0, size.height > 0 else { return }
            let columns = min(count, max(1, Int(sqrt(CGFloat(count) * size.width / size.height).rounded(.up))))
            let rows = (count + columns - 1) / columns
            let pitch = min(size.width / CGFloat(columns), size.height / CGFloat(rows))
            let dot = min(RoomTokens.Sort.dotDiameter, pitch / 2)
            let inset = (pitch - dot) / 2
            let frames = (0..<count).map { index in
                CGRect(x: CGFloat(index % columns) * pitch + inset, y: CGFloat(index / columns) * pitch + inset,
                       width: dot, height: dot)
            }
            for rect in frames { context.stroke(Path(ellipseIn: rect), with: .color(RoomTokens.Surface.line2)) }
            guard !hide.masksNow else { return }
            for band in scale.bands {
                let start = Int(band.start.rounded(.down))
                let end = min(count, Int(band.end.rounded(.up)))
                let color = (RoomTokens.Kind(rawValue: band.kind.rawValue) ?? .system).mark
                for index in start..<end {
                    let rect = frames[index]
                    let leading = max(0, band.start - Double(index))
                    let trailing = min(1, band.end - Double(index))
                    var clipped = context
                    clipped.clip(to: Path(CGRect(x: rect.minX + dot * leading, y: rect.minY,
                                                 width: dot * (trailing - leading), height: dot)))
                    clipped.fill(Path(ellipseIn: rect), with: .color(color))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
