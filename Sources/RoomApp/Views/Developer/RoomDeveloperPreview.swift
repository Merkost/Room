import SwiftUI

/// Before the first scan, Developer shows what it will look for: one planned room per part of the scan, the same rooms
/// the scan then reads. No figure and no zero stands in for a measurement.
struct RoomDeveloperPreview: View {
    struct Part: Equatable, Identifiable {
        let title: String
        let glyph: RoomGlyph
        let detail: String
        var id: String { title }
    }

    static let parts: [Part] = {
        var parts = [
            Part(title: "Projects", glyph: .folder, detail: "Folders your builds can make again, such as node_modules and target"),
            Part(title: "Devices", glyph: .phone, detail: "Simulators and the files kept for connected devices"),
            Part(title: "Storage", glyph: .box, detail: "What Gradle, npm, Homebrew and other tools keep"),
            Part(title: "AI tools", glyph: .spark, detail: "Models, caches and sessions of coding assistants"),
        ]
        #if !ROOM_APP_STORE
        parts.append(Part(title: "Worktrees", glyph: .branch, detail: "Extra working copies made by git and agents"))
        #endif
        return parts
    }()

    /// The width left to the evidence; narrower than a row of rooms, they wrap three to a row.
    @State private var width: CGFloat = 0

    var body: some View {
        let perRow = width >= CGFloat(Self.parts.count) * RoomTokens.Developer.previewMinWidth ? Self.parts.count : 3
        VStack(spacing: RoomTokens.Screen2.planGap) {
            ForEach(Array(stride(from: 0, to: Self.parts.count, by: perRow)), id: \.self) { start in
                // A short last row shares the width rather than leaving a hole.
                HStack(spacing: RoomTokens.Screen2.planGap) {
                    ForEach(Self.parts[start..<min(start + perRow, Self.parts.count)]) { room($0) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("What Room looks for")
    }

    private func room(_ part: Part) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            RoomGlyphView(glyph: part.glyph, size: 18, weight: 1.4)
                .foregroundStyle(RoomTokens.Ink.secondary)
            Spacer(minLength: RoomTokens.Space.inner)
            Text(part.title).font(RoomTokens.Typography.bodyStrong).foregroundStyle(RoomTokens.Ink.graphite)
            Text(part.detail)
                .font(RoomTokens.Typography.caption)
                .foregroundStyle(RoomTokens.Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(RoomTokens.Screen2.planPad)
        .frame(maxWidth: .infinity, minHeight: RoomTokens.Developer.previewHeight, maxHeight: .infinity, alignment: .topLeading)
        .overlay { RoomScanOutline(cornerRadius: RoomTokens.Radius.card, reading: false, done: false) }
        .accessibilityElement(children: .combine)
    }
}
