#if !ROOM_APP_STORE
import AppKit
import SwiftUI

/// Step 3, direct edition: an optional ask under the three choices. It never blocks them, and says so when it is on.
struct RoomOnboardingFullDiskRow: View {
    /// Called before System Settings opens, so a reopened Room can come back to this step.
    let willLeave: () -> Void

    @Environment(\.roomAccent) private var accent
    @State private var status = RoomFullDiskAccess.status()

    private typealias Onboarding = RoomTokens.Onboarding

    var body: some View {
        HStack(spacing: RoomTokens.Space.group) {
            Image(systemName: status == .granted ? "checkmark.circle.fill" : "lock.shield")
                .font(Onboarding.rowGlyph)
                .foregroundStyle(status == .granted ? accent.text : RoomTokens.Ink.secondary)
                .frame(width: Onboarding.rowIcon)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Onboarding.rowTitleGap) {
                Text(RoomOnboardingCopy.fullDiskTitle)
                    .font(Onboarding.rowTitle)
                Text(status == .granted ? RoomOnboardingCopy.fullDiskGranted : RoomOnboardingCopy.fullDiskDetail)
                    .font(Onboarding.rowDetail)
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Spacer(minLength: 0)
            if status != .granted {
                Button(RoomOnboardingCopy.fullDiskAllow) {
                    willLeave()
                    RoomFullDiskAccess.openSettings()
                }
                .roomSecondary()
                .accessibilityIdentifier("RoomOnboardingFullDiskAccess")
                .accessibilityHint(RoomOnboardingCopy.fullDiskDetail)
            }
        }
        .padding(.horizontal, Onboarding.rowInset)
        .frame(maxWidth: .infinity, minHeight: Onboarding.fullDiskHeight, maxHeight: Onboarding.fullDiskHeight)
        .accessibilityElement(children: .contain)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = RoomFullDiskAccess.status()
        }
    }
}
#endif
