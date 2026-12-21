import Foundation

/// The last hour of free-space readings Room already takes, kept in memory only. It notices a fast drop as it
/// happens, before an hourly growth check could explain it.
nonisolated struct RoomFreeSpaceTrend: Equatable, Sendable {
    struct Point: Equatable, Sendable {
        let at: Date
        let free: Int64
    }

    struct Drop: Equatable, Sendable {
        let bytes: Int64
        let since: Date
        let now: Date

        var minutes: Int { max(1, Int((now.timeIntervalSince(since) / 60).rounded())) }

        func line(hidden: Bool) -> String {
            let span = minutes >= 60 ? "in the last hour" : minutes == 1 ? "in a minute" : "in \(minutes) minutes"
            return hidden ? "Free space is falling fast" : "Free space fell \(RoomFormat.gb(bytes)) \(span)"
        }
    }

    static let window: TimeInterval = 3_600
    /// Ordinary use moves free space by less. Below this, nothing is said.
    static let smallestDrop: Int64 = 2_000_000_000
    /// A reading older than this no longer describes now.
    static let stale: TimeInterval = 180
    static let most = 400

    private(set) var points: [Point] = []
    private(set) var volume: String?

    /// Another disk starts over: its numbers are not comparable.
    mutating func record(free: Int64, volume: String?, at: Date) {
        if volume != self.volume { points = []; self.volume = volume }
        if let last = points.last, at < last.at { points = [] }
        points.append(Point(at: at, free: free))
        points.removeAll { at.timeIntervalSince($0.at) > Self.window }
        if points.count > Self.most { points.removeFirst(points.count - Self.most) }
    }

    /// Within this of a level, free space counts as still there.
    static let slack: Int64 = 500_000_000
    /// A fall that ended this long ago is over; the hourly check explains it from here.
    static let settled: TimeInterval = 600

    /// From the most free space in the last hour to the latest reading, when that fall is large and still holds.
    /// The minutes run from when free space last stood near its peak to when it first reached today's level,
    /// so a one-minute download reads as one minute however long ago the peak was.
    func drop(now: Date) -> Drop? {
        guard let latest = points.last, now.timeIntervalSince(latest.at) <= Self.stale else { return nil }
        let recent = points.filter { now.timeIntervalSince($0.at) <= Self.window }
        guard let peak = recent.max(by: { $0.free < $1.free }), peak.at < latest.at else { return nil }
        let fell = peak.free - latest.free
        guard fell >= Self.smallestDrop,
              let began = recent.last(where: { $0.free >= peak.free - Self.slack && $0.at < latest.at }),
              let reached = recent.first(where: { $0.at > began.at && $0.free <= latest.free + Self.slack }),
              latest.at.timeIntervalSince(reached.at) <= Self.settled else { return nil }
        return Drop(bytes: fell, since: began.at, now: reached.at)
    }
}
