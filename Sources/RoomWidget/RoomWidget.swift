import RoomCore
import SwiftUI
import WidgetKit

/// Free space on the startup disk, at a glance. Read-only: it measures the volume and opens Room when clicked.
/// Hide sizes comes from Room through the App Group; without it the widget shows no figure.
@main
struct RoomWidgets: WidgetBundle {
    var body: some Widget { RoomFreeSpaceWidget() }
}

struct RoomFreeSpaceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "RoomFreeSpace", provider: RoomGlanceProvider()) { entry in
            RoomGlanceView(reading: entry.reading)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "room://overview"))
        }
        .configurationDisplayName("Free Space")
        .description("How much space is free on your Mac.")
        .supportedFamilies([.systemSmall])
    }
}

struct RoomGlanceEntry: TimelineEntry {
    let date: Date
    let reading: Glance.Reading
}

struct RoomGlanceProvider: TimelineProvider {
    func placeholder(in context: Context) -> RoomGlanceEntry {
        RoomGlanceEntry(date: .now, reading: .hidden)
    }

    func getSnapshot(in context: Context, completion: @escaping (RoomGlanceEntry) -> Void) {
        completion(RoomGlanceEntry(date: .now, reading: context.isPreview ? .hidden : Self.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RoomGlanceEntry>) -> Void) {
        let entry = RoomGlanceEntry(date: .now, reading: Self.read())
        completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(30 * 60))))
    }

    static func read() -> Glance.Reading {
        let hidden = UserDefaults(suiteName: Glance.appGroup)?.object(forKey: Glance.hideKey) as? Bool
        let values = try? URL(fileURLWithPath: "/").resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        return Glance.reading(free: values?.volumeAvailableCapacityForImportantUsage,
                              capacity: values?.volumeTotalCapacity.map(Int64.init), hidden: hidden)
    }
}

struct RoomGlanceView: View {
    let reading: Glance.Reading

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Room", systemImage: "internaldrive")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if case .measured(let free, _) = reading {
                Text(Glance.size(free))
                    .font(.system(.title, design: .rounded, weight: .semibold))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text(Glance.caption(reading)).font(.caption).foregroundStyle(.secondary)
                if let used = Glance.usedFraction(reading) {
                    ProgressView(value: used).progressViewStyle(.linear).accessibilityHidden(true)
                }
            } else {
                Image(systemName: reading == .hidden ? "eye.slash" : "questionmark.circle")
                    .font(.title2).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(Glance.caption(reading)).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
