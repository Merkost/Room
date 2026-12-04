import Foundation
import RoomCore

/// What the Memory screen shows, worked out away from the views.
nonisolated enum RoomMemoryPage {
    /// A pause longer than three 20-second readings (sleep, Room closed) is a gap, not a line.
    static let gapSeconds: Double = 65
    static let backgroundRows = 30

    /// The line covers the readings there are: at least five minutes, so two of them don't look like a trend, and at most an hour.
    static let span: ClosedRange<Double> = 300...3_600

    static func recent(_ samples: [RoomMemorySampleRing.Sample]) -> [RoomMemorySampleRing.Sample] {
        guard let end = samples.last?.at else { return [] }
        return samples.filter { end.timeIntervalSince($0.at) <= span.upperBound }
    }

    /// True once there is a stretch long enough to draw.
    static func hasLine(_ samples: [RoomMemorySampleRing.Sample]) -> Bool {
        runs(samples, size: CGSize(width: 1, height: 1)).contains { $0.count > 1 }
    }

    /// One sentence about the samples on screen. Only the time between neighbouring readings that carry a
    /// pressure level counts; a sleep or a closed screen is never claimed.
    static func pressureSentence(_ window: [RoomMemorySampleRing.Sample]) -> String {
        guard !window.isEmpty else { return "Waiting for the first reading" }
        guard let worst = window.compactMap(\.level).max() else { return "macOS didn’t report pressure" }
        var covered: TimeInterval = 0
        var broken = false
        for (first, second) in zip(window, window.dropFirst()) {
            if first.level != nil, second.level != nil, second.at.timeIntervalSince(first.at) <= gapSeconds {
                covered += second.at.timeIntervalSince(first.at)
            } else {
                broken = true
            }
        }
        let word = worst.word.lowercased()
        let verb = worst == .normal ? "stayed" : "reached"
        let minutes = Int((covered / 60).rounded())
        guard minutes >= 1 else {
            return broken ? "Pressure \(verb) \(word) in the readings so far" : "Pressure is \(word) so far"
        }
        return broken ? "Pressure \(verb) \(word) in \(minutes) min of readings"
            : "Pressure \(verb) \(word) over the last \(minutes) min"
    }

    /// Curve points placed by time, newest at the right edge, split where readings are missing.
    static func runs(_ samples: [RoomMemorySampleRing.Sample], size: CGSize) -> [[CGPoint]] {
        let shown = recent(samples)
        guard let start = shown.first?.at, let end = shown.last?.at,
              let low = shown.map(\.bytes).min(), let high = shown.map(\.bytes).max() else { return [] }
        let seconds = max(end.timeIntervalSince(start), span.lowerBound)
        // The samples sit in the middle of the height, with at least a 3 GB band so a flat minute looks flat.
        let band = max(Double(high - low), 3e9)
        let bottom = Double(low) - band, top = Double(high) + band * 0.5
        var runs: [[CGPoint]] = []
        var previous: Date?
        for sample in shown {
            let x = size.width * CGFloat(1 - end.timeIntervalSince(sample.at) / seconds)
            let y = size.height * CGFloat(1 - (Double(sample.bytes) - bottom) / (top - bottom))
            if let previous, sample.at.timeIntervalSince(previous) <= gapSeconds {
                runs[runs.count - 1].append(CGPoint(x: x, y: y))
            } else {
                runs.append([CGPoint(x: x, y: y)])
            }
            previous = sample.at
        }
        return runs
    }

    /// VoiceOver's words for an app that can be ticked to quit. With Hide on it names nothing and says no size.
    static func appLabel(_ name: String, selected: Bool, hidden: Bool) -> String {
        "\(selected ? "Deselect" : "Select") \(hidden ? "app, name hidden" : name)"
    }

    static func appValue(_ residentBytes: Int64?, hidden: Bool) -> String {
        guard let residentBytes else { return "Not measured" }
        return hidden ? "size hidden" : RoomFormat.memory(residentBytes)
    }

    static func background(_ processes: [MemoryProcess], apps: Set<Int32>) -> [MemoryProcess] {
        processes.filter { !apps.contains($0.id) }
    }

    /// Normal pressure needs no advice, and swap already has its own figure.
    static func advice(_ recommendations: [MemoryRecommendation]) -> [MemoryRecommendation] {
        recommendations.filter { $0.id != "normal" && $0.id != "swap" }
    }
}
