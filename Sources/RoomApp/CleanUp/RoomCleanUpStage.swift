import CoreGraphics
import Foundation
import RoomCore

/// Where everything on Clean Up's picture goes: a room for each thing, its dots, and the room the ticked dots move
/// into. Pure, so the sums and the order are tested.
nonisolated struct RoomCleanUpStage: Equatable, Sendable {
    enum Mode: String, CaseIterable, Sendable { case rooms, age, list }

    struct Dot: Equatable, Sendable {
        var x: CGFloat
        var y: CGFloat
        var radius: CGFloat
    }

    struct Tile: Identifiable, Equatable, Sendable {
        let id: String
        /// How many things it stands for: 1, or what did not fit as a room of its own.
        let count: Int
        let bytes: Int64
        let frame: CGRect
        /// Where each dot lives, and how many of them are leaving.
        let home: [Dot]
        let going: Int
        /// Where the leaving dots land.
        var landing: [Dot] = []
        let isSmall: Bool

        /// The first `going` dots are the ones that leave.
        func target(_ index: Int) -> Dot { index < landing.count ? landing[index] : home[index] }
    }

    struct Metrics: Sendable {
        var gap: CGFloat = 6
        var bagShare: CGFloat = 0.2
        var bagWidth: ClosedRange<CGFloat> = 128...210
        var pad: CGFloat = 11
        var head: CGFloat = 46
        var smallHead: CGFloat = 26
        var smallSide: CGFloat = 78
        var bagHead: CGFloat = 66
        /// How far apart dots may sit, and how much of that a dot fills.
        var pitch: ClosedRange<CGFloat> = 4...24
        var fill: CGFloat = RoomCleanUpStage.fill
        var dot: CGFloat = 3.4
        var axis: CGFloat = 26
        var name: CGFloat = 17
    }

    /// A dot's radius as a share of the space between two dots.
    static let fill: CGFloat = 0.24
    static let mostRooms = 13
    static let mostDots = 800
    static let rest = "rest"
    static let months: [(Int, String)] = [(0, "now"), (6, "6 months"), (12, "1 year"), (24, "2 years")]

    var tiles: [Tile] = []
    var bag: CGRect = .zero
    /// What one dot stands for.
    var unit: Int64 = 0
    /// Whose dots are in the space you get back, first to last.
    var order: [String] = []

    /// The smallest round amount that keeps the picture under `mostDots` dots.
    static func unit(for total: Int64, mostDots: Int = Self.mostDots) -> Int64 {
        let steps: [Int64] = [1, 2, 5].flatMap { step in (0...6).map { step * Int64(pow(10, Double($0))) * 1_000_000 } }.sorted()
        return steps.first { total / $0 <= Int64(mostDots) } ?? steps[steps.count - 1]
    }

    /// `order`: whose dots were already in the space you get back, so one more joins at the end and the rest stay put.
    static func make(items: [RoomCleanUpItem], mode: Mode, size: CGSize, now: Date, hidden: Bool = false, order: [String] = [],
                     metrics: Metrics = Metrics()) -> RoomCleanUpStage {
        guard !items.isEmpty, size.width > 0, size.height > 0 else { return RoomCleanUpStage() }
        let unit = unit(for: RoomCleanUpList.bytes(items))
        let bagWidth = min(metrics.bagWidth.upperBound, max(metrics.bagWidth.lowerBound, size.width * metrics.bagShare))
        let area = CGRect(x: 0, y: 0, width: max(1, size.width - bagWidth - metrics.gap), height: size.height)
        let bag = CGRect(x: size.width - bagWidth, y: 0, width: bagWidth, height: size.height)

        // What gets a room of its own; the rest share one, which opens the list.
        let own = items.count > mostRooms ? Array(items.prefix(mostRooms - 1)) : items
        let others = Array(items.dropFirst(own.count))
        var parts = own.map { (id: $0.id, count: 1, bytes: $0.bytes, going: $0.goingBytes, changed: $0.changedAt) }
        if !others.isEmpty {
            parts.append((id: rest, count: others.count, bytes: RoomCleanUpList.bytes(others),
                          going: RoomCleanUpList.goingBytes(others), changed: nil))
        }
        // With Hide on every room is as big as the next and holds as many dots: both would say how big it is.
        let dots = parts.map { hidden ? 24 : max(1, Int(($0.bytes + unit / 2) / unit)) }
        let going = zip(parts, dots).map { part, dots in
            part.going <= 0 ? 0 : max(1, min(dots, Int((Double(part.going) / Double(max(1, part.bytes)) * Double(dots)).rounded())))
        }

        var stage = RoomCleanUpStage(bag: bag, unit: unit)
        switch mode {
        case .list: return stage
        case .rooms:
            let frames = frames(parts.map { RoomWeighted(id: $0.id, bytes: $0.bytes, isOther: $0.id == rest) }, in: area.size,
                                gap: metrics.gap, hidden: hidden)
            var rooms: [(index: Int, frame: CGRect, inside: CGRect, small: Bool)] = []
            for (index, part) in parts.enumerated() {
                guard let frame = frames[part.id] else { continue }
                let small = frame.width < metrics.smallSide || frame.height < metrics.smallSide
                let head = small ? metrics.smallHead : metrics.head
                let inside = CGRect(x: frame.minX + metrics.pad, y: frame.minY + head, width: max(1, frame.width - metrics.pad * 2),
                                    height: max(1, frame.height - head - metrics.pad))
                rooms.append((index, frame, inside, small))
            }
            // Every dot stands for the same amount, so every dot is the same size.
            let pitch = rooms.map { Self.pitch(dots[$0.index], in: $0.inside.size, range: metrics.pitch) }.min() ?? metrics.pitch.lowerBound
            stage.tiles = rooms.map { room in
                Tile(id: parts[room.index].id, count: parts[room.index].count, bytes: parts[room.index].bytes, frame: room.frame,
                     home: lattice(dots[room.index], in: room.inside, pitch: pitch, metrics: metrics), going: going[room.index],
                     isSmall: room.small)
            }
        case .age:
            let spots = clusters(parts.map { ($0.changed, dots: dots[parts.map(\.id).firstIndex(of: $0.id) ?? 0]) }, in: area, now: now,
                                 metrics: metrics)
            for (index, part) in parts.enumerated() where part.id != rest {
                let spot = spots[index]
                let home = spiral(dots[index], at: spot.center, metrics: metrics)
                let frame = CGRect(x: spot.center.x - spot.radius, y: spot.center.y - spot.radius,
                                   width: spot.radius * 2, height: spot.radius * 2)
                stage.tiles.append(Tile(id: part.id, count: 1, bytes: part.bytes, frame: frame, home: home, going: going[index],
                                        isSmall: spot.radius < metrics.smallHead))
            }
        }
        let landed = stage.tiles.reduce(0) { $0 + $1.going }
        let inside = CGRect(x: bag.minX + metrics.pad, y: bag.minY + metrics.bagHead,
                            width: bag.width - metrics.pad * 2, height: bag.height - metrics.bagHead - metrics.pad)
        // Spaced for everything that could go, so it fills up as things are ticked and no dot moves once it has landed.
        let most = stage.tiles.reduce(0) { $0 + $1.home.count }
        let landing = lattice(landed, in: inside, pitch: min(Self.pitch(most, in: inside.size, range: metrics.pitch),
                                                             (stage.tiles.first?.home.first?.radius ?? metrics.dot) / metrics.fill),
                              metrics: metrics)
        let leaving = stage.tiles.filter { $0.going > 0 }.map(\.id)
        stage.order = order.filter(leaving.contains) + leaving.filter { !order.contains($0) }
        var next = 0
        for index in stage.order.compactMap({ id in stage.tiles.firstIndex { $0.id == id } }) {
            let count = stage.tiles[index].going
            stage.tiles[index].landing = Array(landing[next..<min(landing.count, next + count)])
            next += count
        }
        return stage
    }

    /// Rooms as large as what they hold. Each also needs space for its name, so dots fill large and small rooms alike.
    /// With Hide on every room is as big as the next.
    static func frames<ID: Hashable>(_ parts: [RoomWeighted<ID>], in size: CGSize, gap: CGFloat, hidden: Bool) -> [ID: CGRect] {
        let words = max(1, parts.reduce(Int64(0)) { $0 + $1.bytes } / 24)
        let weighted = parts.map { RoomWeighted(id: $0.id, bytes: hidden ? 1 : $0.bytes + words, isOther: $0.isOther) }
        // Names run across, so a room too narrow for one is laid out again with every room wider and lower.
        var best: (short: CGFloat, rooms: [ID: CGRect])?
        for wider in widenings {
            let bounds = CGRect(x: 0, y: 0, width: (size.width + gap) / wider, height: size.height + gap)
            let rooms = Dictionary(RoomSquarify.layout(weighted, in: bounds).map { placed in
                (placed.id, CGRect(x: placed.rect.minX * wider, y: placed.rect.minY, width: max(1, placed.rect.width * wider - gap),
                                   height: max(1, placed.rect.height - gap)))
            }, uniquingKeysWith: { first, _ in first })
            // How far short of its name each room falls.
            let short = rooms.values.reduce(CGFloat(0)) {
                $0 + max(0, 1 - $1.width / nameWidth) + max(0, 1 - $1.height / nameHeight)
            }
            if short < best?.short ?? .infinity { best = (short, rooms) }
            if short == 0 { break }
        }
        return best?.rooms ?? [:]
    }

    private static let widenings: [CGFloat] = [1, 1.25, 1.5, 1.8, 2.2, 2.7]
    /// What a name and its size need.
    private static let nameWidth: CGFloat = 112
    private static let nameHeight: CGFloat = 46

    /// How many dots fit across and down. The last of each needs only its own width.
    static func grid(_ size: CGSize, pitch: CGFloat) -> (columns: Int, rows: Int) {
        let spare = pitch * (1 - fill * 2)
        return (max(1, Int((size.width + spare) / pitch)), max(1, Int((size.height + spare) / pitch)))
    }

    /// The widest spacing at which all the dots still fit.
    static func pitch(_ count: Int, in size: CGSize, range: ClosedRange<CGFloat>) -> CGFloat {
        var pitch = range.upperBound
        while pitch > range.lowerBound {
            let grid = grid(size, pitch: pitch)
            if grid.columns * grid.rows >= count { break }
            pitch -= 0.25
        }
        return pitch
    }

    /// Rows of dots from the top left, spread so a full row reaches both edges.
    static func lattice(_ count: Int, in rect: CGRect, pitch: CGFloat, metrics: Metrics) -> [Dot] {
        guard count > 0 else { return [] }
        let columns = grid(rect.size, pitch: pitch).columns, radius = pitch * metrics.fill
        let across = columns > 1 ? (rect.width - radius * 2) / CGFloat(columns - 1) : pitch
        return (0..<count).map { index in
            Dot(x: rect.minX + radius + across * CGFloat(index % columns),
                y: rect.minY + radius + pitch * CGFloat(index / columns), radius: radius)
        }
    }

    /// A round cluster, as seeds sit in a sunflower.
    static func spiral(_ count: Int, at center: CGPoint, metrics: Metrics) -> [Dot] {
        (0..<count).map { index in
            let distance = clusterStep(metrics) * sqrt(CGFloat(index) + 0.4), angle = CGFloat(index) * 2.399_963
            return Dot(x: center.x + distance * cos(angle), y: center.y + distance * sin(angle), radius: metrics.dot * 0.86)
        }
    }

    private static func clusterStep(_ metrics: Metrics) -> CGFloat { metrics.dot * 1.28 }

    /// Where an age sits across the picture. Recent months get more room than old ones.
    static func x(months: Double, in area: CGRect, metrics: Metrics) -> CGFloat {
        let edge = metrics.head
        return area.minX + edge + (area.width - edge * 2) * CGFloat(sqrt(min(24, max(0, months)) / 24))
    }

    /// Each cluster as near its age as the others let it be.
    private static func clusters(_ items: [(Date?, dots: Int)], in area: CGRect, now: Date,
                                 metrics: Metrics) -> [(center: CGPoint, radius: CGFloat)] {
        let wanted = items.map { x(months: ($0.0.map { now.timeIntervalSince($0) } ?? 0) / (30.4 * 86_400), in: area, metrics: metrics) }
        let radii = items.map { max(metrics.name, clusterStep(metrics) * sqrt(CGFloat($0.dots)) + metrics.dot) }
        let middle = (area.height - metrics.axis) / 2
        var spots = items.indices.map { index in
            CGPoint(x: wanted[index], y: middle + (index.isMultiple(of: 2) ? -1 : 1) * CGFloat(12 + index * 9))
        }
        for _ in 0..<420 {
            for a in spots.indices {
                spots[a].x += (wanted[a] - spots[a].x) * 0.06
                spots[a].y += (middle - spots[a].y) * 0.012
                for b in spots.indices where b != a {
                    let dx = spots[a].x - spots[b].x, dy = abs(spots[a].y - spots[b].y) < 0.1 ? 0.1 : spots[a].y - spots[b].y
                    let distance = max(0.1, hypot(dx, dy))
                    let overlap = radii[a] + radii[b] + metrics.name * 2 - distance
                    guard overlap > 0 else { continue }
                    let push = CGPoint(x: dx / distance * overlap * 0.16, y: dy / distance * overlap * 0.4)
                    spots[a].x += push.x; spots[a].y += push.y
                    spots[b].x -= push.x; spots[b].y -= push.y
                }
                spots[a].x = min(max(spots[a].x, area.minX + radii[a]), area.maxX - radii[a])
                spots[a].y = min(max(spots[a].y, radii[a]), area.height - metrics.axis - metrics.name - radii[a])
            }
        }
        return items.indices.map { (center: spots[$0], radius: radii[$0]) }
    }
}
