import RoomCore
import SwiftUI

/// The top bar's right end, one capsule: Go to with its shortcut, then History and Settings.
struct RoomTopBarActions: View {
    let model: RoomViewModel
    let destination: RoomDestination
    let openGoTo: () -> Void
    let show: (RoomDestination) -> Void

    @Environment(\.roomAccent) private var accent

    var body: some View {
        HStack(spacing: RoomTokens.Dock.barPadding) {
            Button(action: openGoTo) {
                HStack(spacing: RoomTokens.Space.tight) {
                    RoomGlyphView(glyph: .search, size: 13, weight: 1.6)
                    Text("Go to").font(RoomTokens.Dock.barText)
                    Text(verbatim: "⌘K").font(RoomTokens.Dock.barShortcut).foregroundStyle(RoomTokens.Ink.tertiary)
                }
                .foregroundStyle(RoomTokens.Ink.secondary)
                .padding(.horizontal, RoomTokens.Space.row)
                .frame(height: RoomTokens.Dock.barIcon)
                .contentShape(Capsule())
            }
            .buttonStyle(RoomHoverButtonStyle(cornerRadius: RoomTokens.Dock.barIcon / 2))
            .help("Go to (⌘K)")
            .accessibilityLabel("Go to")
            .accessibilityHint("Command K")
            .accessibilityIdentifier("RoomGoTo")
            Rectangle().fill(RoomTokens.Surface.line)
                .frame(width: 0.5, height: RoomTokens.Dock.barIcon / 2)
            RoomHistoryButton(model: model) { show(.history) }
                .buttonStyle(RoomHoverButtonStyle(cornerRadius: RoomTokens.Dock.barIcon / 2,
                                                  showsFeedback: destination != .history))
                .background { if destination == .history { Circle().fill(accent.wash) } }
                .foregroundStyle(destination == .history ? accent.text : RoomTokens.Ink.secondary)
                .accessibilityAddTraits(destination == .history ? [.isSelected] : [])
                .accessibilityIdentifier("RoomNavigation-history")
            Button { show(.settings) } label: {
                RoomGlyphView(glyph: .settings)
                    .foregroundStyle(destination == .settings ? accent.text : RoomTokens.Ink.secondary)
                    .frame(width: RoomTokens.Dock.barIcon, height: RoomTokens.Dock.barIcon)
                    .background { if destination == .settings { Circle().fill(accent.wash) } }
                    .contentShape(Circle())
            }
            .buttonStyle(RoomHoverButtonStyle(cornerRadius: RoomTokens.Dock.barIcon / 2,
                                              showsFeedback: destination != .settings))
            .help("Settings (⌘7)")
            .accessibilityLabel(RoomPlacePlan.title(.settings))
            .accessibilityAddTraits(destination == .settings ? [.isSelected] : [])
            .accessibilityIdentifier("RoomNavigation-settings")
        }
        .padding(RoomTokens.Dock.barPadding)
        .roomBarSurface(Capsule())
    }
}
