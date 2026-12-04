import AppKit
import RoomCore
import SwiftUI

/// Memory's headline and supporting line (nav-v3): "9 of 16 GB in use", "Pressure is normal".
nonisolated struct RoomMemoryWords: Equatable, Sendable {
    let headline: RoomHeadline
    let supporting: String

    static func make(usedBytes: Int64?, totalBytes: Int64?, pressureRaw: String?) -> RoomMemoryWords {
        guard let used = usedBytes, used > 0, let total = totalBytes, total > 0 else {
            return RoomMemoryWords(headline: .words("Reading memory"), supporting: "Pressure shows in a moment")
        }
        let usedText = RoomFormat.memory(used), totalText = RoomFormat.memory(total)
        // "9 of 16 GB": one unit when both are in GB, so the number leads.
        let figure = usedText.hasSuffix(" GB") && totalText.hasSuffix(" GB") ? String(usedText.dropLast(3)) : usedText
        let level = pressureRaw.flatMap(RoomPressureLevel.init(memoryPressureRaw:))
        let supporting = level.map { "Pressure is \($0.word.lowercased())" } ?? "Pressure is unknown right now"
        return RoomMemoryWords(headline: RoomHeadline(figure: figure, words: "of \(totalText) in use"), supporting: supporting)
    }

    enum Part: Hashable, Sendable {
        case apps, system, compressed, free

        var title: String {
            switch self {
            case .apps: "Apps"
            case .system: "System"
            case .compressed: "Compressed"
            case .free: "Available"
            }
        }

        var hint: String {
            switch self {
            case .apps: "What your apps and their helpers use."
            case .system: "Wired memory. macOS can’t compress it or move it to disk."
            case .compressed: "Less used memory, squeezed to make space."
            case .free: "Free, or holding files macOS drops when an app needs the space."
            }
        }
    }

    /// What fills the memory; together they are all of it. Without a reading there are none, never zeros, and without a
    /// wired reading that part stays inside Apps.
    static func parts(used: Int64, total: Int64, compressed: Int64, wired: Int64?) -> [(part: Part, bytes: Int64)] {
        guard used > 0, total >= used else { return [] }
        let compressed = max(0, min(used, compressed)), system = max(0, min(used - compressed, wired ?? 0))
        return [(.apps, used - compressed - system), (.system, system), (.compressed, compressed), (.free, total - used)]
            .filter { $0.1 > 0 }
    }
}

extension RoomTokens {
    enum Memory2 {
        static let curveHeight: CGFloat = 64
        static let curveStroke: CGFloat = 1.6
        static let nowDot: CGFloat = 9
        static let nowHalo: CGFloat = 4
        static let rowIcon: CGFloat = 20
    }
}

/// Memory in use over the last readings, an hour at most. It changes only when a reading arrives.
struct RoomMemoryCurve: View {
    let samples: [RoomMemorySampleRing.Sample]
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide

    var body: some View {
        Canvas { context, size in
            // Room for the now-dot's halo at the right edge.
            let inset = RoomTokens.Memory2.nowDot / 2 + RoomTokens.Memory2.nowHalo
            let runs = RoomMemoryPage.runs(samples,
                                           size: CGSize(width: max(0, size.width - inset), height: size.height))
            // Fewer than two readings is not a line yet: a planned baseline holds its place.
            if !runs.contains(where: { $0.count > 1 }) {
                var baseline = Path()
                baseline.move(to: CGPoint(x: 0, y: size.height - 1))
                baseline.addLine(to: CGPoint(x: size.width, y: size.height - 1))
                context.stroke(baseline, with: .color(RoomTokens.Surface.line2),
                               style: StrokeStyle(lineWidth: 1, dash: RoomTokens.OverviewPlan.dashedWall.dash))
                return
            }
            for points in runs {
                guard let first = points.first, let last = points.last, points.count > 1 else { continue }
                // Smoothed through the midpoints, so a busy minute reads as a swell rather than a saw.
                var line = Path()
                line.move(to: first)
                if points.count > 2 {
                    for index in 1..<(points.count - 1) {
                        let point = points[index], next = points[index + 1]
                        line.addQuadCurve(to: CGPoint(x: (point.x + next.x) / 2, y: (point.y + next.y) / 2), control: point)
                    }
                }
                line.addLine(to: last)
                var area = line
                area.addLine(to: CGPoint(x: last.x, y: size.height))
                area.addLine(to: CGPoint(x: first.x, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .color(accent.wash))
                context.stroke(line, with: .color(RoomTokens.Ink.graphite),
                               style: StrokeStyle(lineWidth: RoomTokens.Memory2.curveStroke, lineCap: .round, lineJoin: .round))
            }
            guard let now = runs.last?.last else { return }
            let d = RoomTokens.Memory2.nowDot, halo = RoomTokens.Memory2.nowHalo
            context.fill(Path(ellipseIn: CGRect(x: now.x - d / 2 - halo, y: now.y - d / 2 - halo,
                                                width: d + halo * 2, height: d + halo * 2)), with: .color(accent.wash))
            context.fill(Path(ellipseIn: CGRect(x: now.x - d / 2, y: now.y - d / 2, width: d, height: d)),
                         with: .color(accent.text))
        }
        .opacity(hide.masksNow ? 0.35 : 1)
        .overlay {
            if !RoomMemoryPage.hasLine(samples) {
                Text("The line draws itself as Room takes readings")
                    .font(RoomTokens.Typography.caption)
                    .foregroundStyle(RoomTokens.Ink.secondary)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Memory in use")
        .accessibilityValue(RoomMemoryPage.pressureSentence(RoomMemoryPage.recent(samples)))
    }
}

/// All of the memory as rooms: what uses it, and what is available as rings.
struct RoomMemoryRooms: View {
    let parts: [(part: RoomMemoryWords.Part, bytes: Int64)]
    @Environment(\.roomHide) private var hide

    var body: some View {
        GeometryReader { area in
            let frames = RoomCleanUpStage.frames(parts.map { RoomWeighted(id: $0.part, bytes: $0.bytes, isOther: $0.part == .free) },
                                                 in: area.size, gap: RoomTokens.Screen2.planGap, hidden: hide.masksNow)
            ZStack(alignment: .topLeading) {
                ForEach(parts, id: \.part) { part, bytes in
                    if let frame = frames[part] {
                        RoomDotTile(name: part.title, value: RoomFormat.memory(bytes), color: color(part), size: frame.size,
                                    rings: part == .free, lit: true, hint: part.hint)
                            .offset(x: frame.minX, y: frame.minY)
                    }
                }
            }
        }
    }

    private func color(_ part: RoomMemoryWords.Part) -> Color {
        switch part {
        case .apps: RoomTokens.Kind.developer.mark
        case .system: RoomTokens.Kind.documents.mark
        case .compressed: RoomTokens.Kind.media.mark
        case .free: RoomTokens.Ink.tertiary
        }
    }
}

/// A running app's real icon; Hide shows a blank tile; a process without an app shows a quiet tile.
struct RoomProcessIcon: View {
    let pid: Int32
    var name: String? = nil
    var size: CGFloat = RoomTokens.Screen2.icon
    @Environment(\.roomHide) private var hide

    var body: some View {
        Group {
            if hide.masksNow {
                RoundedRectangle(cornerRadius: RoomTokens.Screen2.iconRadius).fill(RoomTokens.Surface.tile)
            } else if let icon = NSRunningApplication(processIdentifier: pid)?.icon {
                Image(nsImage: icon).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                RoomThingIcon(path: nil, name: name, fallback: .window, size: size)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
