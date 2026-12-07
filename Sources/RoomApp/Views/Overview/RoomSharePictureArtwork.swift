import RoomCore
import SwiftUI

/// A print-sized, static view shared by the sheet preview and the PNG export.
struct RoomSharePictureArtwork: View {
    let picture: RoomSharePicture
    let date: Date

    let scheme: ColorScheme
    var contrast: ColorSchemeContrast = .standard
    var locale: Locale = .current

    private typealias T = RoomTokens.SharePicture

    private var appearance: RoomDS.Appearance {
        RoomDS.Swatch.resolve(dark: scheme == .dark, highContrast: contrast == .increased)
    }

    private var capacityGB: Double { Double(picture.capacityBytes) / 1e9 }

    var dotScaleCaption: String {
        let unit = RoomPure.gbPerDot(capacityGB: capacityGB)
        let amount = RoomFormat.gb(Int64(unit * 1e9), hero: false, locale: locale)
        return String(localized: "Each dot is about \(amount)", locale: locale)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            masthead
            Spacer(minLength: RoomTokens.Space.group)
            headline
            Spacer(minLength: RoomTokens.Space.group)
            Canvas { context, size in
                drawPlan(in: context, size: size)
            }
            .frame(height: T.planHeight)
            .padding(.horizontal, -T.roomGap)
            .accessibilityHidden(true)
            legend.padding(.top, RoomTokens.Space.group)
        }
        .padding(T.margin)
        .frame(width: T.size.width, height: T.size.height)
        .foregroundStyle(color(T.ink))
        .background(color(T.paper))
    }

    private var masthead: some View {
        HStack(spacing: RoomTokens.Space.tight) {
            RoomMark().fill(style: FillStyle(eoFill: true))
                .frame(width: T.markSize, height: T.markSize)
                .padding(.leading, -T.markSize * 12 / 64)
                .accessibilityHidden(true)
            Text("Room").font(T.brand)
            Spacer()
            Text(date.formatted(.dateTime.month(.wide).year().locale(locale)))
                .font(T.legend)
                .foregroundStyle(color(T.quietInk))
        }
    }

    private var headline: some View {
        let free = RoomFormat.gb(picture.freeBytes, hero: true, locale: locale)
        let used = RoomFormat.gb(picture.usedBytes, hero: false, locale: locale)
        return VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.row) {
                Text(free).font(T.hero).tracking(T.heroTracking)
                Text("free").font(T.suffix)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            Text("\(used) used").font(RoomTokens.Typography.section).foregroundStyle(color(T.quietInk))
        }
        .accessibilityElement(children: .combine)
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: T.legendColumn), alignment: .leading)],
                      alignment: .leading, spacing: RoomTokens.Space.tight) {
                ForEach(picture.legend, id: \.self) { room in
                    HStack(spacing: RoomTokens.Space.tight) {
                        legendMark(room).frame(width: T.legendMark, height: T.legendMark)
                            .accessibilityHidden(true)
                        Text(picture.title(room))
                    }
                }
            }
            Text(dotScaleCaption)
        }
        .font(T.legend)
        .foregroundStyle(color(T.quietInk))
    }

    @ViewBuilder private func legendMark(_ room: RoomPlanRoom) -> some View {
        switch room {
        case .free: Circle().strokeBorder(color(T.free), lineWidth: RoomTokens.Dots.freeRingStroke)
        case .notMapped: Rectangle().strokeBorder(color(T.quietInk), style: RoomTokens.OverviewPlan.dashedWall)
        case .kind: Circle().fill(kind(room).map { color($0.mark) } ?? color(T.quietInk))
        }
    }

    private func drawPlan(in context: GraphicsContext, size: CGSize) {
        let layout = RoomDotPlan.make(capacityGB: capacityGB,
            freeGB: Double(picture.freeBytes) / 1e9, kinds: picture.kindValues, size: size, inset: T.dotInset)
        let dots = Dictionary(grouping: layout.dots, by: \.room)
        for room in layout.rooms {
            let bounds = room.rect.insetBy(dx: T.roomGap, dy: T.roomGap)
            guard bounds.width > 0, bounds.height > 0 else { continue }
            let wall = Path(roundedRect: bounds, cornerRadius: T.roomRadius)
            var centers = (dots[room.id] ?? []).map(\.center)
            if case .kind = room.id, !centers.isEmpty {
                // Keep the dot count and diameter. Compact rooms use more than one row when that gives the dots room.
                let inset = room.rect.insetBy(dx: T.dotInset, dy: T.dotInset)
                let balancedPitch = sqrt(inset.width * inset.height / CGFloat(centers.count))
                centers = RoomPure.dotsInRect(centers.count, in: inset, pitch: min(layout.pitch, balancedPitch))
            }
            let marks = Path { path in
                for center in centers {
                    let r = layout.radius
                    path.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                }
            }
            var roomContext = context
            roomContext.clip(to: wall)
            switch room.id {
            case .free:
                context.stroke(wall, with: .color(color(T.rule)), lineWidth: RoomTokens.OverviewPlan.wall)
                roomContext.stroke(marks, with: .color(color(T.free)), lineWidth: RoomTokens.Dots.freeRingStroke)
            case .notMapped:
                context.stroke(wall, with: .color(color(T.unscanned)), style: RoomTokens.OverviewPlan.dashedWall)
                let texture = Path { path in
                    for y in stride(from: bounds.minY + T.dotInset, to: bounds.maxY, by: T.dotInset) {
                        for x in stride(from: bounds.minX + T.dotInset, to: bounds.maxX, by: T.dotInset) {
                            let dot = RoomTokens.OverviewPlan.gridPoint
                            path.addEllipse(in: CGRect(x: x, y: y, width: dot, height: dot))
                        }
                    }
                }
                roomContext.fill(texture, with: .color(color(T.unscanned)))
            case .kind:
                guard let kind = kind(room.id) else { continue }
                context.fill(wall, with: .color(color(kind.fill).opacity(T.roomWash)))
                roomContext.fill(marks, with: .color(color(kind.mark)))
            }
        }
    }

    private func kind(_ room: RoomPlanRoom) -> RoomDS.Kind? {
        guard case .kind(let value) = room else { return nil }
        return RoomDS.Kind(rawValue: value)
    }

    private func color(_ swatch: RoomDS.Swatch) -> Color {
        Color(nsColor: swatch.value(appearance).nsColor)
    }

    func rasterize() -> CGImage? {
        let renderer = ImageRenderer(content: self)
        renderer.scale = T.scale
        renderer.isOpaque = true
        return renderer.cgImage
    }
}
