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
        static let curveStroke: CGFloat = 1.6
        static let nowDot: CGFloat = 9
        static let nowHalo: CGFloat = 4
        static let rowIcon: CGFloat = 20
    }
}

/// The cursor snaps to an observed sample. Pressure and bytes refer to that same instant.
struct RoomMemoryCurve: View {
    let samples: [RoomMemorySampleRing.Sample]
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @State private var fraction: Double?

    private var selected: RoomMemorySampleRing.Sample? {
        guard !hide.masksNow, let fraction, RoomMemoryPage.hasLine(samples) else { return nil }
        return RoomMemoryPage.reading(samples, at: fraction)
    }

    private var inset: CGFloat { RoomTokens.Memory2.nowDot / 2 + RoomTokens.Memory2.nowHalo }

    var body: some View {
        let shown = RoomMemoryPage.recent(samples)
        let picked = selected
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            HStack(spacing: RoomTokens.Space.row) {
                if let picked {
                    Text(picked.at, format: .dateTime.hour().minute().second())
                    Text(RoomFormat.memory(picked.bytes)).fontWeight(.semibold).foregroundStyle(accent.text)
                    if let level = picked.level { Text(level.title) }
                } else if !hide.masksNow, let axis = RoomMemoryPage.timeAxis(shown), RoomMemoryPage.hasLine(shown) {
                    Text(axis.lowerBound, format: .dateTime.hour().minute())
                    Spacer(minLength: 0)
                    if !RoomMemoryPage.isCurrent(shown, now: .now) || zip(shown, shown.dropFirst()).contains(where: {
                        $1.at.timeIntervalSince($0.at) > RoomMemoryPage.gapSeconds
                    }), let caption = RoomMemoryPage.chartCaption(shown, now: .now) {
                        Text(caption)
                        Spacer(minLength: 0)
                    }
                    Text(axis.upperBound, format: .dateTime.hour().minute())
                }
            }
            .font(RoomTokens.Typography.captionNumeric)
            .foregroundStyle(RoomTokens.Ink.secondary)
            .frame(height: RoomTokens.Screen2.supportingLine)
            .lineLimit(1)

            GeometryReader { area in
                let width = max(1, area.size.width - inset)
                chart(shown, width: width, selected: picked)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point):
                            fraction = hide.masksNow ? nil : min(1, max(0, point.x / width))
                        case .ended: fraction = nil
                        }
                    }
            }
        }
        .onChange(of: hide.masksNow) { fraction = nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Memory in use")
        .accessibilityValue(spokenReadout(shown, picked: picked))
        .accessibilityAdjustableAction { direction in
            guard !hide.masksNow, let axis = RoomMemoryPage.timeAxis(shown) else { return }
            let index = picked.flatMap { shown.firstIndex(of: $0) } ?? shown.count - 1
            let next = min(shown.count - 1, max(0, index + (direction == .increment ? 1 : -1)))
            fraction = shown[next].at.timeIntervalSince(axis.lowerBound) / axis.upperBound.timeIntervalSince(axis.lowerBound)
        }
    }

    private func spokenReadout(_ shown: [RoomMemorySampleRing.Sample], picked: RoomMemorySampleRing.Sample?) -> String {
        guard !hide.masksNow, let reading = picked ?? shown.last else { return RoomMemoryPage.pressureSentence(shown) }
        return [reading.at.formatted(date: .omitted, time: .standard), RoomFormat.memory(reading.bytes), reading.level?.title]
            .compactMap { $0 }.joined(separator: ", ")
    }

    private func chart(_ shown: [RoomMemorySampleRing.Sample], width: CGFloat,
                       selected: RoomMemorySampleRing.Sample?) -> some View {
        Canvas { context, size in
            let runs = RoomMemoryPage.runs(shown, size: CGSize(width: width, height: size.height))
            let lineStyle = StrokeStyle(lineWidth: RoomTokens.Memory2.curveStroke, lineCap: .round, lineJoin: .round)
            for fraction in [0.25, 0.5, 0.75, 1.0] {
                let y = size.height * fraction - 1
                var grid = Path()
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: width, y: y))
                context.stroke(grid, with: .color(RoomTokens.Surface.line2),
                               style: StrokeStyle(lineWidth: 0.7, dash: RoomTokens.OverviewPlan.dashedWall.dash))
            }
            guard !hide.masksNow, runs.contains(where: { $0.count > 1 }) else { return }
            for points in runs {
                guard let first = points.first, let last = points.last, points.count > 1 else { continue }
                var line = Path()
                line.addLines(points)
                var area = line
                area.addLine(to: CGPoint(x: last.x, y: size.height))
                area.addLine(to: CGPoint(x: first.x, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .linearGradient(Gradient(colors: [accent.wash, accent.wash.opacity(0.12)]),
                                                      startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                context.stroke(line, with: .color(accent.text), style: lineStyle)
            }
            guard var point = runs.last?.last else { return }
            if let selected, let index = shown.firstIndex(of: selected) {
                point = runs.flatMap { $0 }[index]
                var cursor = Path()
                cursor.move(to: CGPoint(x: point.x, y: 0))
                cursor.addLine(to: CGPoint(x: point.x, y: size.height))
                context.stroke(cursor, with: .color(RoomTokens.Ink.secondary), lineWidth: 1)
            }
            let d = RoomTokens.Memory2.nowDot, halo = RoomTokens.Memory2.nowHalo
            let dot = CGRect(x: point.x - d / 2, y: point.y - d / 2, width: d, height: d)
            context.fill(Path(ellipseIn: dot.insetBy(dx: -halo, dy: -halo)), with: .color(accent.wash))
            context.fill(Path(ellipseIn: dot), with: .color(accent.text))
        }
        .opacity(hide.masksNow ? 0.35 : 1)
        .overlay {
            if hide.masksNow || !RoomMemoryPage.hasLine(shown) {
                Text(hide.masksNow ? "Readings hidden" : "Waiting for more readings")
                    .font(RoomTokens.Typography.caption)
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .padding(RoomTokens.Space.tight)
                    .background(RoomTokens.Surface.canvas)
            }
        }
    }
}

/// The full memory allocation beside the time series. The numbers are components, not process totals.
struct RoomMemoryBreakdown: View {
    let parts: [(part: RoomMemoryWords.Part, bytes: Int64)]

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
            ForEach(parts, id: \.part) { entry in
                HStack(spacing: RoomTokens.Space.row) {
                    Circle().fill(color(entry.part)).frame(width: 8, height: 8)
                    Text(entry.part.title).font(RoomTokens.Screen2.listName)
                    Spacer()
                    RoomMaskable(RoomFormat.memory(entry.bytes)).font(RoomTokens.Screen2.listValue)
                }
                .help(entry.part.hint)
                .accessibilityElement(children: .combine)
                .accessibilityHint(entry.part.hint)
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
