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
        /// Includes a cluster's caption so the text and any action symbol are clickable.
        let buttonFrame: CGRect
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
        var extraHeight: CGFloat = 36
        var name: CGFloat = 17
        var labelWidth: CGFloat = 104
    }

    /// A dot's radius as a share of the space between two dots.
    static let fill: CGFloat = 0.24
    static let mostRooms = 13
    static let mostDots = 800
    static let rest = "rest"
    static let extraLabelWidth: CGFloat = 136
    static let months: [(Int, String)] = [(0, "now"), (6, "6 months"), (12, "1 year"), (24, "2 years")]

    var tiles: [Tile] = []
    var bag: CGRect = .zero
    /// Only measured dates go on the axis. The list button below it also
    /// carries the dots of smaller places that didn't fit on the timeline.
    var axisY: CGFloat?
    var showsActions = false
    var undatedCount = 0
    var extraIDs: Set<String> = []
    /// What one dot stands for.
    var unit: Int64 = 0
    /// Whose dots are in the space you get back, first to last.
    var order: [String] = []

    /// The smallest round amount that keeps the picture under `mostDots` dots.
    static func unit(for total: Int64, mostDots: Int = Self.mostDots) -> Int64 {
        var scale: Int64 = 1_000_000
        for _ in 0...12 {
            for step: Int64 in [1, 2, 5] {
                let amount = scale * step
                if total / amount <= Int64(mostDots) { return amount }
            }
            if scale > Int64.max / 10 { break }
            scale *= 10
        }
        return .max
    }

    /// One visible place or the remaining places behind a single button.
    private struct Part {
        let id: String
        let count: Int
        let bytes: Int64
        let dots: Int
        let going: Int

        init(id: String, count: Int, bytes: Int64, chosen: Int64, unit: Int64, hidden: Bool) {
            self.id = id
            self.count = count
            self.bytes = bytes
            dots = Self.dotCount(bytes, unit: unit, hidden: hidden)
            if chosen <= 0 {
                going = 0
            } else if hidden {
                // A partial fill would disclose the fraction selected.
                going = dots
            } else {
                let fraction = min(1, Double(chosen) / Double(max(1, bytes)))
                going = max(1, Int((fraction * Double(dots)).rounded()))
            }
        }

        static func dotCount(_ bytes: Int64, unit: Int64, hidden: Bool) -> Int {
            hidden ? 24 : max(1, Int((Double(bytes) / Double(unit)).rounded()))
        }

        func tile(_ frame: CGRect, home: [Dot], small: Bool, button: CGRect? = nil) -> Tile {
            Tile(id: id, count: count, bytes: bytes, frame: frame, buttonFrame: button ?? frame, home: home,
                 going: going, isSmall: small)
        }
    }

    /// `order`: whose dots were already in the space you get back, so one more joins at the end and the rest stay put.
    static func make(items: [RoomCleanUpItem], mode: Mode, size: CGSize, now: Date, hidden: Bool = false, order: [String] = [],
                     metrics: Metrics = Metrics()) -> RoomCleanUpStage {
        guard !items.isEmpty, size.width > 0, size.height > 0 else { return RoomCleanUpStage() }
        let unit = unit(for: RoomCleanUpList.bytes(items))
        let bagWidth = min(metrics.bagWidth.upperBound, max(metrics.bagWidth.lowerBound, size.width * metrics.bagShare))
        let area = CGRect(x: 0, y: 0, width: max(1, size.width - bagWidth - metrics.gap), height: size.height)
        let bag = CGRect(x: size.width - bagWidth, y: 0, width: bagWidth, height: size.height)

        var stage = RoomCleanUpStage(bag: bag, unit: unit)
        guard mode != .list else { return stage }

        let dated = mode == .age ? items.filter { $0.changedAt != nil } : []
        if dated.isEmpty {
            // Keep every room usable when a scan has no dates to plot.
            let count = items.count > mostRooms ? mostRooms - 1 : items.count
            let parts = stage.parts(own: items.prefix(count), others: Array(items.dropFirst(count)), hidden: hidden)
            let bounds = CGSize(width: area.width, height: max(1, area.height - (mode == .age ? metrics.axis : 0)))
            stage.tiles = rooms(parts, in: bounds, hidden: hidden, metrics: metrics)
        } else {
            let undated = items.filter { $0.changedAt == nil }
            stage.plot(dated, undated: undated, in: area, now: now, hidden: hidden, metrics: metrics)
        }
        stage.land(after: order, metrics: metrics)
        return stage
    }

    private mutating func parts(own: ArraySlice<RoomCleanUpItem>, others: [RoomCleanUpItem], hidden: Bool) -> [Part] {
        var parts = own.map { Part(id: $0.id, count: 1, bytes: $0.bytes, chosen: $0.goingBytes, unit: unit, hidden: hidden) }
        if !others.isEmpty {
            extraIDs = Set(others.lazy.map(\.id))
            parts.append(Part(id: Self.rest, count: others.count, bytes: RoomCleanUpList.bytes(others),
                              chosen: RoomCleanUpList.goingBytes(others), unit: unit, hidden: hidden))
        }
        return parts
    }

    /// A group of unrelated dates has no position on an age axis. Put all
    /// overflow and undated places in a separate row that opens just those IDs.
    private mutating func plot(_ dated: [RoomCleanUpItem], undated: [RoomCleanUpItem], in area: CGRect,
                               now: Date, hidden: Bool, metrics: Metrics) {
        showsActions = dated.contains { !$0.tickable } || undated.contains { !$0.tickable }
        let samples = dated.prefix(Self.mostRooms).compactMap { item in
            item.changedAt.map { (date: $0, dots: Part.dotCount(item.bytes, unit: unit, hidden: hidden)) }
        }
        var height = area.height
        var spots: [Cluster] = []
        var layout = metrics
        if samples.count == dated.count && undated.isEmpty {
            (spots, layout) = Self.clusters(samples, in: area, now: now, metrics: metrics, actions: showsActions)
        }
        if spots.count < dated.count + undated.count {
            height = max(1, area.height - metrics.extraHeight - metrics.gap)
            let timed = CGRect(x: 0, y: 0, width: area.width, height: height)
            let smaller = Array(samples.prefix(Self.mostRooms - 1))
            (spots, layout) = Self.clusters(smaller, in: timed, now: now, metrics: metrics, actions: showsActions)
        }
        axisY = height - metrics.axis / 2
        undatedCount = undated.count
        let others = Array(dated.dropFirst(spots.count)) + undated
        let parts = parts(own: dated.prefix(spots.count), others: others, hidden: hidden)
        tiles = zip(parts, spots).map { part, spot in
            let home = Self.spiral(part.dots, at: spot.center, metrics: layout)
            let frame = CGRect(x: spot.center.x - spot.radius, y: spot.center.y - spot.radius,
                               width: spot.radius * 2, height: spot.radius * 2)
            return part.tile(frame, home: home, small: !spot.named, button: spot.button)
        }
        guard let extra = parts.last, extra.id == Self.rest else { return }
        let frame = CGRect(x: 0, y: height + metrics.gap, width: area.width, height: metrics.extraHeight)
        let inside = CGRect(x: Self.extraLabelWidth, y: frame.minY + metrics.gap,
                            width: max(1, area.width - Self.extraLabelWidth - metrics.pad), height: frame.height - 2 * metrics.gap)
        let pitch = min(layout.dot * 0.86 / metrics.fill, Self.pitch(extra.dots, in: inside.size, range: metrics.pitch))
        var home = Self.lattice(extra.dots, in: inside, pitch: pitch, metrics: metrics)
        if let first = home.first, let last = home.last {
            let shift = inside.midY - (first.y + last.y) / 2
            for index in home.indices { home[index].y += shift }
        }
        tiles.append(extra.tile(frame, home: home, small: false))
    }

    private static func rooms(_ parts: [Part], in bounds: CGSize, hidden: Bool, metrics: Metrics) -> [Tile] {
        let weights = parts.map { RoomWeighted(id: $0.id, bytes: $0.bytes, isOther: $0.id == rest) }
        var frames = Self.frames(weights, in: bounds, gap: metrics.gap, hidden: hidden)
        // Reserve more space for the names only when a very large place
        // would otherwise squash the smallest buttons below their labels.
        if !hidden {
            for divisor: Int64 in [12, 6, 3, 1] {
                if frames.values.allSatisfy({ $0.width >= metrics.smallSide && $0.height >= nameHeight }) { break }
                frames = Self.frames(weights, in: bounds, gap: metrics.gap, hidden: false, divisor: divisor)
            }
        }
        var rooms: [(part: Part, frame: CGRect, inside: CGRect, small: Bool)] = []
        for part in parts {
            guard let frame = frames[part.id] else { continue }
            let small = frame.width < metrics.smallSide || frame.height < metrics.smallSide
            let head = small ? metrics.smallHead : metrics.head
            let inside = CGRect(x: frame.minX + metrics.pad, y: frame.minY + head, width: max(1, frame.width - metrics.pad * 2),
                                height: max(1, frame.height - head - metrics.pad))
            rooms.append((part, frame, inside, small))
        }
        let pitch = rooms.map { Self.pitch($0.part.dots, in: $0.inside.size, range: metrics.pitch) }.min() ?? metrics.pitch.lowerBound
        return rooms.map { room in
            let home = lattice(room.part.dots, in: room.inside, pitch: pitch, metrics: metrics)
            return room.part.tile(room.frame, home: home, small: room.small)
        }
    }

    private mutating func land(after previous: [String], metrics: Metrics) {
        let landed = tiles.reduce(0) { $0 + $1.going }
        let inside = CGRect(x: bag.minX + metrics.pad, y: bag.minY + metrics.bagHead,
                            width: max(1, bag.width - metrics.pad * 2), height: max(1, bag.height - metrics.bagHead - metrics.pad))
        // Space for the whole selection keeps dots still when another place is added.
        let most = tiles.reduce(0) { $0 + $1.home.count }
        let pitch = min(Self.pitch(most, in: inside.size, range: metrics.pitch),
                        (tiles.first?.home.first?.radius ?? metrics.dot) / metrics.fill)
        let landing = Self.lattice(landed, in: inside, pitch: pitch, metrics: metrics)
        let leaving = tiles.filter { $0.going > 0 }.map(\.id)
        order = previous.filter(leaving.contains) + leaving.filter { !previous.contains($0) }
        var next = 0
        for index in order.compactMap({ id in tiles.firstIndex { $0.id == id } }) {
            let count = tiles[index].going
            tiles[index].landing = Array(landing[next..<min(landing.count, next + count)])
            next += count
        }
    }

    /// Rooms as large as what they hold. Each also needs space for its name, so dots fill large and small rooms alike.
    /// With Hide on every room is as big as the next.
    static func frames<ID: Hashable>(_ parts: [RoomWeighted<ID>], in size: CGSize, gap: CGFloat, hidden: Bool,
                                     divisor: Int64 = 24) -> [ID: CGRect] {
        let words = max(1, RoomCleanUpList.sum(parts.lazy.map(\.bytes)) / divisor)
        let weighted = parts.map { RoomWeighted(id: $0.id, bytes: hidden ? 1 : RoomCleanUpList.sum([$0.bytes, words]), isOther: $0.isOther) }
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
        let capacity = grid(rect.size, pitch: pitch)
        var pitch = pitch
        if capacity.columns * capacity.rows < count {
            // A compact row or a very small room can need tighter spacing than
            // the normal lower bound. Keep the final row inside the same tile.
            let width = max(1, rect.width), height = max(1, rect.height)
            let wide = min(count, max(1, Int(ceil(sqrt(CGFloat(count) * width / height)))))
            let tall = (count + wide - 1) / wide
            pitch = min(pitch, width / CGFloat(wide), height / CGFloat(tall))
        }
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

    private struct Cluster {
        let button: CGRect
        let radius: CGFloat
        let named: Bool
        var center: CGPoint { CGPoint(x: button.midX, y: button.minY + radius) }
    }

    /// The nearest free position is either our preferred one or next to an
    /// existing label or button. Try those edges directly, including when
    /// several items have exactly the same date.
    private static func nearestSlot(to wanted: CGPoint, size: CGSize, in bounds: CGRect,
                                    taken: [CGRect], gap: CGFloat) -> CGRect? {
        guard size.width <= bounds.width, size.height <= bounds.height else { return nil }
        let x = min(max(bounds.minX, wanted.x - size.width / 2), bounds.maxX - size.width)
        let y = min(max(bounds.minY, wanted.y - size.height / 2), bounds.maxY - size.height)
        var xs = [x, bounds.minX, bounds.maxX - size.width]
        var ys = [y, bounds.minY, bounds.maxY - size.height]
        for box in taken {
            xs += [box.minX - gap - size.width, box.maxX + gap]
            ys += [box.minY - gap - size.height, box.maxY + gap]
        }
        let blocked = taken.map { $0.insetBy(dx: -gap / 2, dy: -gap / 2) }
        var best: CGRect?
        var score = CGFloat.infinity
        for left in xs where left >= bounds.minX && left + size.width <= bounds.maxX + 0.001 {
            let dx = abs(left - x)
            // The age reads across. Prefer moving vertically, and never push
            // an item across the whole timeline to find an empty spot.
            if dx > bounds.width / 5 || dx >= score { continue }
            for top in ys where top >= bounds.minY && top + size.height <= bounds.maxY + 0.001 {
                let cost = dx + abs(top - y) / 4
                guard cost < score else { continue }
                let box = CGRect(origin: CGPoint(x: left, y: top), size: size)
                guard !blocked.contains(where: box.intersects) else { continue }
                best = box
                score = cost
                if cost == 0 { return best }
            }
        }
        return best
    }

    /// Keep one dot size across the chart. A crowded date first gets a
    /// tighter spiral. Anything that still cannot fit joins the list button.
    private static func clusters(_ samples: [(date: Date, dots: Int)], in area: CGRect, now: Date,
                                 metrics: Metrics, actions: Bool) -> (spots: [Cluster], metrics: Metrics) {
        let bounds = CGRect(x: 0, y: 0, width: area.width, height: max(1, area.height - metrics.axis))
        var best: [Cluster] = []
        var chosen = metrics
        for scale: CGFloat in [1, 0.86, 0.72, 0.58, 0.44] {
            var layout = metrics
            layout.dot *= scale
            var boxes: [CGRect] = []
            var spots: [Cluster] = []
            for (index, sample) in samples.enumerated() {
                let radius = max(metrics.name, clusterStep(layout) * sqrt(CGFloat(sample.dots)) + layout.dot)
                let named = actions || radius >= metrics.smallHead
                let caption = metrics.labelWidth + (actions ? metrics.name + metrics.gap : 0)
                let size = CGSize(width: named ? max(2 * radius, caption) : 2 * radius,
                                  height: 2 * radius + (named ? metrics.name : 0))
                let months = now.timeIntervalSince(sample.date) / (30.4 * 86_400)
                let shift = CGFloat((index % 4) * 11 + 13) * (index.isMultiple(of: 2) ? -1 : 1)
                let wanted = CGPoint(x: x(months: months, in: area, metrics: metrics), y: bounds.midY + shift)
                guard let box = nearestSlot(to: wanted, size: size, in: bounds, taken: boxes, gap: metrics.gap) else { break }
                boxes.append(box)
                spots.append(Cluster(button: box, radius: radius, named: named))
            }
            if spots.count > best.count {
                best = spots
                chosen = layout
            }
            if spots.count == samples.count { break }
        }
        return (best, chosen)
    }
}
