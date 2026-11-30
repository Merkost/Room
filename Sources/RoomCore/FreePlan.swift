/// One thing a plan can include. `ready` items are matched by a cleanup rule of Room's; the rest are the person's call.
public struct FreePlanItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let bytes: Int64
    public let label: RoomLossLabel
    public let ready: Bool
    public let ticked: Bool

    public init(id: String, name: String, bytes: Int64, label: RoomLossLabel, ready: Bool, ticked: Bool) {
        self.id = id
        self.name = name
        self.bytes = bytes
        self.label = label
        self.ready = ready
        self.ticked = ticked
    }
}

/// A list toward a goal, cheapest to lose first. It orders and counts what there is; ticking stays where it was.
public struct FreePlan: Equatable, Sendable {
    public let target: Int64
    public let ready: [FreePlanItem]
    public let yours: [FreePlanItem]
    /// The row at which everything from the top down would reach the goal, or nil when it all falls short.
    public let enoughAt: String?

    private var all: [FreePlanItem] { ready + yours }
    public var tickedBytes: Int64 { all.filter(\.ticked).reduce(0) { $0 + $1.bytes } }
    public var everythingBytes: Int64 { all.reduce(0) { $0 + $1.bytes } }
    public var shortfall: Int64 { max(0, target - tickedBytes) }

    public static func make(target: Int64, items: [FreePlanItem]) -> FreePlan {
        func ordered(_ ready: Bool) -> [FreePlanItem] {
            items.filter { $0.ready == ready && $0.bytes > 0 }.sorted {
                if $0.label.loss != $1.label.loss { return $0.label.loss < $1.label.loss }
                return $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes
            }
        }
        let ready = ordered(true), yours = ordered(false)
        var total: Int64 = 0
        let enough = (ready + yours).first {
            total += $0.bytes
            return total >= target
        }
        return FreePlan(target: target, ready: ready, yours: yours, enoughAt: enough?.id)
    }

    public static func suggestedTarget(free: Int64, goal: Int64?) -> Int64 {
        guard let goal, goal > free else { return 20_000_000_000 }
        return max(1_000_000_000, goal - free)
    }
}
