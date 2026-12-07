import RoomCore
import SwiftUI

/// Said under a receipt when less came back than left Trash: how much, and on request the usual reasons.
struct RoomShortfallView: View {
    let missing: Int64
    @Environment(\.roomHide) private var hide
    @Environment(\.roomAccent) private var accent
    @State private var showsWhy = false
    @State private var snapshots: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.row) {
                Text(hide.masksNow ? "Less came back than left Trash" : RoomShortfall.headline(missing: missing, format: RoomFormat.gb))
                    .foregroundStyle(RoomTokens.Ink.secondary)
                Button(showsWhy ? "Hide reasons" : "Why") { showsWhy.toggle() }
                    .roomLink(accent)
                    .accessibilityHint("Shows the usual reasons space does not come back")
            }
            if showsWhy {
                VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                    ForEach(RoomShortfall.reasons(snapshots: snapshots), id: \.self) { reason in
                        Text(reason).foregroundStyle(RoomTokens.Ink.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .task {
                    snapshots = await RoomLocalSnapshots.session.value()
                }
            }
        }
        .font(RoomTokens.Typography.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
