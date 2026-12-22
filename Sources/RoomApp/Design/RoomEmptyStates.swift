import SwiftUI

/// A result or explanation inside a working screen, with a quiet recovery action when available.
struct RoomEmptyFeedback<Actions: View>: View {
    let title: String
    let message: String
    let symbol: String
    var prominent = false
    @ViewBuilder let actions: () -> Actions
    @Environment(\.roomAccent) private var accent

    var body: some View {
        HStack(alignment: .top, spacing: RoomTokens.Space.inner) {
            Image(systemName: symbol)
                .font(RoomTokens.Typography.lead)
                .foregroundStyle(accent.text)
                .frame(width: prominent ? RoomTokens.Space.breath2 : 34,
                       height: prominent ? RoomTokens.Space.breath2 : 34)
                .background(accent.wash, in: .rect(cornerRadius: RoomTokens.Radius.row))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                Text(title)
                    .font(prominent ? RoomTokens.Typography.title : RoomTokens.Typography.section)
                    .foregroundStyle(RoomTokens.Ink.graphite)
                    .accessibilityHeading(.h2)
                Text(message)
                    .font(RoomTokens.Typography.body)
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                actions().padding(.top, prominent ? RoomTokens.Space.tight : 0)
            }
        }
        .padding(prominent ? RoomTokens.Space.group : RoomTokens.Space.inner)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(prominent ? RoomTokens.Surface.group : RoomTokens.Surface.canvas,
                    in: .rect(cornerRadius: RoomTokens.Radius.card))
        .roomPanelArrival()
    }
}
