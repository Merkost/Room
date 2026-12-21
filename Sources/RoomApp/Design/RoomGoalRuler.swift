import Foundation

nonisolated enum RoomGoalRuler {
    // Board v4 (B4 d38, `55-patterns.js` RUL): 2.4 pt per GB, detents every 10 GB, labels every 50, range 20 … 200 GB,
    // rubber band past the ends (dimension 40), arrows ±10, Page ±50, release velocity clamped to ±3 pt/ms.
    static let pointsPerGB: Double = 2.4
    static let stepGB: Double = 10
    static let labelEveryGB: Double = 50
    static let minimumGB: Double = 20
    static let maximumGB: Double = 200
    static let rubberDimension: Double = 40
    static let maxReleaseVelocity: Double = 3      // pt per ms

    /// Upper end for this Mac: never more than capacity − 10 GB.
    static func upperGB(capacityGB: Double) -> Double { min(maximumGB, max(minimumGB, capacityGB - stepGB)) }

    /// Value shown while dragging: 1:1 inside the range, rubber-banded outside it.
    static func dragValue(startGB: Double, dragPoints: Double, capacityGB: Double, amountLimit: Double? = nil) -> Double {
        let lo = amountLimit == nil ? minimumGB : 0
        let v = startGB - dragPoints / pointsPerGB, hi = amountLimit ?? upperGB(capacityGB: capacityGB)
        if v < lo { return lo - RoomPure.rubber(lo - v, dimension: rubberDimension) }
        if v > hi { return hi + RoomPure.rubber(v - hi, dimension: rubberDimension) }
        return v
    }

    /// Where a release comes to rest: Apple's projection, then the nearest 10 GB detent inside the range.
    static func restingGB(currentGB: Double, releaseVelocityPtPerMS v: Double, capacityGB: Double,
                          amountLimit: Double? = nil) -> Double {
        let clamped = max(-maxReleaseVelocity, min(maxReleaseVelocity, v))
        let target = currentGB - RoomPure.project(velocityPtPerMS: clamped) / pointsPerGB
        if let amountLimit { return RoomPure.nearestStep(target, step: 1, min: 0, max: amountLimit) }
        return RoomPure.nearestStep(target, step: stepGB, min: minimumGB, max: upperGB(capacityGB: capacityGB))
    }

    /// Detent index crossed during a drag; a change plays NSHapticFeedbackManager .alignment once.
    static func detent(_ gb: Double) -> Int { Int((gb / stepGB).rounded()) }
}
nonisolated enum RoomGoalRulerBridge {
    static let bytesPerGB: Int64 = 1_000_000_000
    // Mirrors RoomMenuBarSettings.minimumGoalBytes / maximumGoalBytes / goalStepBytes in the app.
    static let minimumGoalBytes = RoomMenuBarSettings.minimumGoalBytes
    static let maximumGoalBytes = RoomMenuBarSettings.maximumGoalBytes
    static let goalStepBytes = RoomMenuBarSettings.goalStepBytes

    /// RoomGoalRuler.upperGB is capacity − 10 GB, which is off the 10 GB grid on most disks (128 GB → 118). The
    /// highest value the ruler may rest on or write is the detent at or below it (128 GB → 110).
    static func upperDetentGB(capacityGB: Double) -> Double {
        max(RoomGoalRuler.minimumGB, (RoomGoalRuler.upperGB(capacityGB: capacityGB) / 10).rounded(.down) * 10)
    }

    /// The only value the ruler ever writes: a resting detent converted to bytes, kept inside this Mac's range and
    /// re-validated with Settings' 20…200 GB clamp.
    static func storedBytes(restingGB: Double, capacityGB: Double) -> Int64 {
        guard restingGB.isFinite, capacityGB.isFinite else { return minimumGoalBytes }
        let gb = min(upperDetentGB(capacityGB: capacityGB), max(RoomGoalRuler.minimumGB, (restingGB / 10).rounded() * 10))
        let bytes = Int64(gb / 10) * goalStepBytes
        return RoomMenuBarSettings.clampGoalBytes(bytes)
    }

    static func gb(_ bytes: Int64) -> Double { Double(bytes) / Double(bytesPerGB) }

    /// Keyboard (PE-15): ←/→ ±10, Page ±50, Home/End to ends, through the ruler's own range for this Mac.
    enum Key { case left, right, pageUp, pageDown, home, end }
    static func step(_ bytes: Int64, key: Key, capacityGB: Double) -> Int64 {
        let gb = gb(bytes), hi = upperDetentGB(capacityGB: capacityGB)
        let next: Double
        switch key {
        case .left: next = gb - 10
        case .right: next = gb + 10
        case .pageDown: next = gb - 50
        case .pageUp: next = gb + 50
        case .home: next = RoomGoalRuler.minimumGB
        case .end: next = hi
        }
        return storedBytes(restingGB: RoomPure.nearestStep(next, step: 10, min: RoomGoalRuler.minimumGB, max: hi), capacityGB: capacityGB)
    }

    /// A one-time plan can use the whole disk. Keep an existing larger target editable,
    /// including after sharing space. The recurring menu-bar goal keeps its own range.
    static let maximumAmountGB = 100_000
    static let maximumAmountBytes = Int64(maximumAmountGB) * bytesPerGB

    static func amountLimit(capacityBytes: Int64, requested: Int64) -> Double {
        let disk = gb(max(0, capacityBytes)).rounded(.down)
        let current = gb(max(0, requested)).rounded(.up)
        return min(Double(maximumAmountGB), max(RoomGoalRuler.maximumGB, disk, current))
    }

    static func amountBytes(_ gb: Double, limit: Double) -> Int64 {
        Int64(min(limit, max(0, gb.rounded()))) * bytesPerGB
    }

    /// Accept decimal Finder units when pasting. Bare numbers are gigabytes.
    static func typedAmount(_ text: String, separator: String = Locale.current.decimalSeparator ?? ".",
                            maximum: Int64 = maximumGoalBytes) -> Int64? {
        guard !separator.isEmpty, text.utf8.count <= 80 else { return nil }
        var number = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let unit = number.suffix(2).lowercased()
        let multiplier: Int64
        let decimals: Int
        switch unit {
        case "mb": (multiplier, decimals) = (1_000_000, 6)
        case "tb": (multiplier, decimals) = (1_000_000_000_000, 12)
        default: (multiplier, decimals) = (bytesPerGB, 9)
        }
        if ["mb", "gb", "tb"].contains(unit) {
            number = number.dropLast(2).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let parts = number.components(separatedBy: separator)
        guard parts.count <= 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let whole = Int64(parts[0]), whole <= min(maximum, maximumAmountBytes) / multiplier else { return nil }
        let fraction = parts.count == 2 ? parts[1] : ""
        guard fraction.count <= decimals,
              let remainder = Int64(fraction + String(repeating: "0", count: decimals - fraction.count)) else { return nil }
        let bytes = whole * multiplier + remainder
        return bytes <= min(maximum, maximumAmountBytes) ? bytes : nil
    }

    static func stepAmount(_ bytes: Int64, key: Key, maximum: Int64) -> Int64 {
        let highest = min(maximum, maximumAmountBytes)
        let current = min(max(0, bytes), highest)
        switch key {
        case .left: return max(0, current - bytesPerGB)
        case .right: return min(highest, current + bytesPerGB)
        case .pageDown: return max(0, current - 10 * bytesPerGB)
        case .pageUp: return min(highest, current + 10 * bytesPerGB)
        case .home: return 0
        case .end: return highest
        }
    }

    /// Detents crossed between two continuous values: one haptic `.alignment` per crossing (PE-13).
    static func detentsCrossed(from a: Double, to b: Double) -> Int { abs(RoomGoalRuler.detent(b) - RoomGoalRuler.detent(a)) }
}
