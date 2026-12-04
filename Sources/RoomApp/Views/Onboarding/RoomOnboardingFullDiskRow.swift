#if !ROOM_APP_STORE
import SwiftUI

/// Step 3, direct edition: an optional ask under the three choices. It never blocks them, and says so when it is on.
struct RoomOnboardingFullDiskRow: View {
    /// Called before System Settings opens, so a reopened Room can come back to this step.
    let willLeave: () -> Void

    @Environment(\.roomAccent) private var accent
    private let access = RoomFullDiskAccess.shared

    private typealias Onboarding = RoomTokens.Onboarding

    var body: some View {
        HStack(spacing: RoomTokens.Space.group) {
            Image(systemName: access.step == .on ? "checkmark.circle.fill" : "lock.shield")
                .font(Onboarding.rowGlyph)
                .foregroundStyle(access.step == .on ? accent.text : RoomTokens.Ink.secondary)
                .frame(width: Onboarding.rowIcon)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Onboarding.rowTitleGap) {
                Text(RoomFullDiskAccessWords.title)
                    .font(Onboarding.rowTitle)
                Text(RoomFullDiskAccessWords.detail(access.step))
                    .font(Onboarding.rowDetail)
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Spacer(minLength: 0)
            if access.step != .on {
                RoomFullDiskAccessButton(willLeave: willLeave)
                    .roomSecondary()
            }
        }
        .padding(.horizontal, Onboarding.rowInset)
        .frame(maxWidth: .infinity, minHeight: Onboarding.fullDiskHeight, maxHeight: Onboarding.fullDiskHeight)
        .accessibilityElement(children: .contain)
    }
}
#endif
