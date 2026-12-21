#if !ROOM_APP_STORE
import RoomCore
import SwiftUI

/// What grew between the last two readings, from the hourly growth check.
struct RoomGrowthPopover: View {
    let news: RoomGrowthNews
    @Environment(\.roomHide) private var hide

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
            RoomListPart(title: "What grew")
            Text(RoomGrowth.summary(news, now: Date(), hidden: hide.masksNow, format: RoomFormat.gb))
                .font(RoomTokens.Typography.caption)
                .foregroundStyle(RoomTokens.Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(news.causes.enumerated()), id: \.offset) { _, cause in
                HStack {
                    RoomMaskable(cause.name, kind: .name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    RoomMaskable("+" + RoomFormat.gb(cause.grew)).monospacedDigit()
                }
                .font(RoomTokens.Typography.body)
                .accessibilityElement(children: .combine)
            }
            Text("Room checks hourly while growth alerts are on, and sooner when free space drops.")
                .font(RoomTokens.Typography.caption)
                .foregroundStyle(RoomTokens.Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(RoomTokens.Space.group)
        .frame(width: 300)
    }
}
#endif
