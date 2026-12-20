import RoomCore
import SwiftUI

/// Overview's floor plan: one room per kind, sized by GB and filled with dots in the kind's colour. The dots that could
/// go are bright, the rest step back; Free is rings. Pure, so the numbers and order are tested.
nonisolated struct RoomOverviewFloorPlan: Equatable, Sendable {
    struct Room: Equatable, Sendable, Identifiable {
        enum Fill: Equatable, Sendable { case kind(String), other, notMapped, free }
        let fill: Fill
        let title: String
        let bytes: Int64
        /// How much of it could go.
        var couldGo: Int64 = 0
        var id: String {
            switch fill { case .kind(let raw): raw; case .other: "other"; case .notMapped: "not-mapped"; case .free: "free" }
        }
        var isFree: Bool { fill == .free }
    }

    let rooms: [Room]
    let capacityBytes: Int64

    static let maxKinds = 5

    /// `kinds` are StorageKind raw values with decimal GB (RoomHomeKinds). Without a home map the used space is one
    /// quiet "Used" room: Room never guesses what is inside.
    static func make(kinds: [(String, Double)]?, notMappedBytes: Int64, freeBytes: Int64, capacityBytes: Int64,
                     couldGo: [String: Int64] = [:]) -> RoomOverviewFloorPlan {
        var rooms: [Room] = []
        if let kinds, !kinds.isEmpty {
            let sorted = kinds.map { (raw: $0.0, bytes: Int64($0.1 * 1e9)) }.filter { $0.bytes > 0 }.sorted { $0.bytes > $1.bytes }
            for kind in sorted.prefix(maxKinds) {
                rooms.append(Room(fill: .kind(kind.raw), title: title(kind.raw), bytes: kind.bytes,
                                  couldGo: min(kind.bytes, couldGo[kind.raw] ?? 0)))
            }
            let rest = sorted.dropFirst(maxKinds).reduce(Int64(0)) { $0 + $1.bytes }
            if rest > 0 { rooms.append(Room(fill: .other, title: "Other", bytes: rest)) }
            if capacityBytes > 0, Double(notMappedBytes) / Double(capacityBytes) >= 0.05 {
                rooms.append(Room(fill: .notMapped, title: "Not scanned", bytes: notMappedBytes))
            }
        } else if capacityBytes > freeBytes {
            rooms.append(Room(fill: .notMapped, title: "Used", bytes: capacityBytes - freeBytes))
        }
        rooms.append(Room(fill: .free, title: "Free", bytes: max(0, freeBytes)))
        return RoomOverviewFloorPlan(rooms: rooms, capacityBytes: capacityBytes)
    }

    static func title(_ raw: String) -> String {
        switch raw {
        case "developer": "Developer"
        case "media": "Media"
        case "documents": "Documents"
        case "apps": "Apps"
        case "archives": "Archives"
        case "system": "System"
        case "hidden": "Hidden files"
        default: raw.capitalized
        }
    }

    /// What a room holds when its name alone could mislead. It names no file, so Hide leaves it in place.
    static func explanation(_ room: Room) -> String? {
        guard case .kind(let raw) = room.fill else { return nil }
        return StorageKind(rawValue: raw)?.explanation
    }

    static func glyph(_ raw: String) -> RoomGlyph {
        switch raw {
        case "developer": .term
        case "media": .film
        case "documents": .doc
        case "apps": .grid
        case "archives": .box
        case "hidden": .eye
        default: .settings
        }
    }

    /// A treemap with Free last. Every room also gets space for its name, so the dots fill large and small rooms alike. With Hide on every room is as big as
    /// the next, since an area would say how big it is.
    static func frames(_ rooms: [Room], in size: CGSize, gap: CGFloat, hidden: Bool = false) -> [String: CGRect] {
        let words = rooms.reduce(Int64(0)) { $0 + $1.bytes } / 16
        let weighted = rooms.map { RoomWeighted(id: $0.id, bytes: hidden ? 1 : $0.bytes + words, isOther: $0.isFree) }
        let bounds = CGRect(x: 0, y: 0, width: size.width + gap, height: size.height + gap)
        return Dictionary(RoomSquarify.layout(weighted, in: bounds).map { placed in
            (placed.id, CGRect(x: placed.rect.minX, y: placed.rect.minY, width: max(1, placed.rect.width - gap),
                               height: max(1, placed.rect.height - gap)))
        }, uniquingKeysWith: { first, _ in first })
    }

    /// What one dot stands for, so the whole Mac is a few hundred of them.
    var unit: Int64 { RoomCleanUpStage.unit(for: capacityBytes) }

    /// One spacing for the whole plan, since every dot stands for the same amount.
    @MainActor func pitch(_ frames: [String: CGRect]) -> CGFloat {
        let pad = RoomTokens.Screen2.planPad
        // Used space nobody has looked into is still space: alone, it has its dots too.
        return rooms.filter { $0.fill != .notMapped || rooms.count == 2 }.compactMap { room in
            frames[room.id].map { frame in
                RoomCleanUpStage.pitch(dots(room.bytes), in: CGSize(width: frame.width - pad * 2,
                                                                    height: frame.height - RoomTokens.Screen2.planDotsTop - pad),
                                       range: RoomCleanUpStage.Metrics().pitch)
            }
        }.min() ?? RoomTokens.Screen2.planPitch
    }

    func dots(_ bytes: Int64) -> Int { bytes <= 0 ? 0 : max(1, Int((bytes + unit / 2) / unit)) }

    func percent(of room: Room) -> Int {
        capacityBytes > 0 ? Int((Double(room.bytes) / Double(capacityBytes) * 100).rounded()) : 0
    }
}

/// The plan drawn: kind rooms with dots in their data colour, Free as rings. No motion at rest; a change in size
/// eases on the slow room spring.
struct RoomOverviewFloorPlanView: View {
    /// What the Used room says in its corner while nothing has looked inside it, and the way to look where there is one.
    struct Prompt {
        let title: String
        var disabled = false
        var action: (() -> Void)? = nil
    }

    let plan: RoomOverviewFloorPlan
    var prompt: Prompt?

    @Environment(\.roomMotion) private var motion
    @Environment(\.roomAccent) private var accent
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.roomHide) private var hide
    @State private var hovered: String?

    var body: some View {
        GeometryReader { geometry in
            let frames = RoomOverviewFloorPlan.frames(plan.rooms, in: geometry.size, gap: RoomTokens.Screen2.planGap,
                                                      hidden: hide.masksNow)
            let pitch = hide.masksNow ? RoomTokens.Screen2.planPitch : plan.pitch(frames)
            ZStack(alignment: .topLeading) {
                ForEach(plan.rooms) { room in
                    let frame = frames[room.id] ?? .zero
                    roomView(room, pitch: pitch, compact: frame.width < RoomTokens.Screen2.planMinFreeWidth)
                        .frame(width: frame.width, height: frame.height)
                        // Pointing at a room tints that room and nothing else, so the page never shifts or flashes.
                        .overlay {
                            RoundedRectangle(cornerRadius: RoomTokens.Screen2.planRadius)
                                .fill(RoomTokens.Surface.hover)
                                .opacity(hovered == room.id ? 1 : 0)
                                .allowsHitTesting(false)
                        }
                        .onHover { inside in hovered = inside ? room.id : (hovered == room.id ? nil : hovered) }
                        .help(share(room))
                        .offset(x: frame.minX, y: frame.minY)
                }
            }
            .animation(motion.animation(RoomTokens.Motion.room, fallback: nil), value: frames)
        }
        // At least the mockup's 226 pt; a taller window gives the plan the extra room instead of an empty band.
        .frame(minHeight: RoomTokens.Screen2.planHeight, maxHeight: .infinity)
        .layoutPriority(1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Floor plan of this Mac")
    }

    private func share(_ room: RoomOverviewFloorPlan.Room) -> String {
        let name = room.isFree ? "Free space" : room.title
        let share = hide.masksNow ? name : "\(name) \(name.hasSuffix("files") ? "are" : "is") \(plan.percent(of: room))% of this Mac"
        return [share, RoomOverviewFloorPlan.explanation(room)].compactMap { $0 }.joined(separator: ". ")
    }

    private func roomView(_ room: RoomOverviewFloorPlan.Room, pitch: CGFloat, compact: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: RoomTokens.Screen2.planRadius)
        return ZStack(alignment: .topLeading) {
            if room.isFree {
                shape.strokeBorder(RoomTokens.Surface.line, lineWidth: 1)
            } else if room.fill == .notMapped, prompt == nil {
                // Planned walls, as before a scan: Room has not looked inside.
                RoomScanOutline(cornerRadius: RoomTokens.Screen2.planRadius, reading: false, done: false)
            } else {
                shape.fill(dotColor(room).opacity(RoomTokens.CleanUp.wash))
            }
            // With Hide on the count would say how big it is, so the dots only fill the room.
            RoomPlanDots(color: dotColor(room), rings: room.isFree, ringOpacity: RoomContrast.ringOpacity(contrast),
                         count: hide.masksNow ? nil : plan.dots(room.bytes), pitch: pitch, bright: hide.masksNow ? 0 : plan.dots(room.couldGo),
                         dims: !room.isFree)
                .padding(.top, RoomTokens.Screen2.planDotsTop)
                .padding([.horizontal, .bottom], RoomTokens.Screen2.planPad)
                .opacity(room.fill == .notMapped && prompt == nil ? 0 : 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if !compact, case .kind(let raw) = room.fill {
                        RoomGlyphView(glyph: RoomOverviewFloorPlan.glyph(raw), size: 14, weight: 1.5)
                            .foregroundStyle(kindColor(raw))
                    } else if !compact, room.fill == .other {
                        RoomGlyphView(glyph: .box, size: 14, weight: 1.5).foregroundStyle(RoomTokens.Ink.secondary)
                    }
                    Text(room.title)
                        .font(RoomTokens.Typography.bodyStrong)
                        .foregroundStyle(room.isFree ? accent.text : RoomTokens.Ink.graphite)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                roomAmounts(room)
                    .font(RoomTokens.Typography.captionNumeric)
                    .lineLimit(1)
            }
            .padding(.horizontal, compact ? RoomTokens.Space.row : RoomTokens.Screen2.planPad)
            .padding(.vertical, RoomTokens.Screen2.planPad)
            if room.fill == .notMapped, let prompt {
                Group {
                    if let action = prompt.action {
                        Button(prompt.title, action: action).buttonStyle(RoomPressStyle()).foregroundStyle(accent.text)
                            .disabled(prompt.disabled)
                    } else {
                        Text(prompt.title).foregroundStyle(RoomTokens.Ink.secondary)
                    }
                }
                .font(RoomTokens.Typography.body.weight(.medium))
                .padding(RoomTokens.Screen2.planPad)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .clipShape(shape)
        // The room reads as one thing, except where it also holds its words and the way to fill it.
        .accessibilityElement(children: room.fill == .notMapped && prompt != nil ? .contain : .ignore)
        .accessibilityLabel(room.title)
        .accessibilityHint(RoomOverviewFloorPlan.explanation(room) ?? "")
        .accessibilityValue(hide.masksNow ? "size hidden" : RoomFormat.gb(room.bytes)
            + (room.couldGo > 0 ? ", \(RoomFormat.gb(room.couldGo)) could go" : ""))
    }

    private func roomAmounts(_ room: RoomOverviewFloorPlan.Room) -> some View {
        let measured = RoomMaskable(RoomFormat.gb(room.bytes)).foregroundStyle(RoomTokens.Ink.secondary)
        return ViewThatFits(in: .horizontal) {
            if room.couldGo > 0 {
                HStack(spacing: RoomTokens.Space.tight) {
                    measured.fixedSize()
                    Spacer(minLength: 0)
                    RoomMaskable(RoomFormat.gb(room.couldGo))
                        .fontWeight(.semibold).foregroundStyle(dotColor(room)).fixedSize()
                }
            }
            measured
        }
    }

    private func kindColor(_ raw: String) -> Color {
        (RoomTokens.Kind(rawValue: raw) ?? .system).mark
    }

    private func dotColor(_ room: RoomOverviewFloorPlan.Room) -> Color {
        switch room.fill {
        case .kind(let raw): kindColor(raw)
        case .other, .notMapped, .free: RoomTokens.Ink.tertiary
        }
    }
}

/// A lattice of dots (or rings for Free), drawn once per size change; no animation at rest.
struct RoomPlanDots: View {
    let color: Color
    var rings = false
    var ringOpacity: Double = 1
    /// Nil fills the space.
    var count: Int? = nil
    var pitch: CGFloat = RoomTokens.Screen2.planPitch
    /// The first dots, which could go.
    var bright = 0
    /// Or the share of them that is going, where the view does not count them itself.
    var brightShare: Double?
    var dims = false

    var body: some View {
        Canvas { context, size in
            let d = pitch * RoomCleanUpStage.fill * 2
            let (columns, rows) = RoomCleanUpStage.grid(size, pitch: pitch)
            // A full row reaches both edges.
            let across = columns > 1 ? (size.width - d) / CGFloat(columns - 1) : pitch
            let total = min(count ?? .max, rows * columns)
            let bright = brightShare.map { max(1, Int(($0 * Double(total)).rounded())) } ?? bright
            for index in 0..<total {
                let rect = CGRect(x: CGFloat(index % columns) * across, y: CGFloat(index / columns) * pitch, width: d, height: d)
                if rings {
                    context.stroke(Path(ellipseIn: rect.insetBy(dx: 0.6, dy: 0.6)), with: .color(color.opacity(ringOpacity)),
                                   lineWidth: RoomTokens.Dots.freeRingStroke)
                } else {
                    let shown = dims && index >= bright ? color.opacity(RoomTokens.CleanUp.staying) : color
                    context.fill(Path(ellipseIn: rect), with: .color(shown))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
