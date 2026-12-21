#if !ROOM_APP_STORE
import SwiftUI

/// The one next step for Full Disk Access: turn it on, reopen Room, or manage it. The caller picks the style.
struct RoomFullDiskAccessButton: View {
    var willLeave: () -> Void = {}
    private let access = RoomFullDiskAccess.shared

    var body: some View {
        Button(RoomFullDiskAccessWords.button(access.step)) {
            willLeave()
            access.step == .reopen ? access.reopen() : access.openSettings()
        }
        .help(access.step == .reopen ? "" : RoomFullDiskAccessWords.hint)
        .accessibilityHint(RoomFullDiskAccessWords.hint)
        .accessibilityIdentifier("RoomFullDiskAccess")
    }
}

/// A quiet link where a protected folder is missing from what Room shows. Nothing once access is on.
struct RoomFullDiskAccessLink: View {
    @Environment(\.roomAccent) private var accent
    private let access = RoomFullDiskAccess.shared

    var body: some View {
        if access.step != .on {
            Button(access.step == .reopen ? RoomFullDiskAccessWords.button(.reopen) : RoomFullDiskAccessWords.link) {
                access.step == .reopen ? access.reopen() : access.openSettings()
            }
            .roomLink(accent)
            .help(RoomFullDiskAccessWords.detail(access.step))
            .accessibilityIdentifier("RoomFullDiskAccessLink")
        }
    }
}

/// Settings: what it does, whether it is on, and the next step.
struct RoomFullDiskAccessSettingsRow: View {
    @Environment(\.roomAccent) private var accent
    private let access = RoomFullDiskAccess.shared

    var body: some View {
        HStack(spacing: RoomTokens.Space.row) {
            Image(systemName: access.step == .on ? "checkmark.circle.fill" : "lock.shield")
                .foregroundStyle(access.step == .on ? accent.text : RoomTokens.Ink.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                Text(RoomFullDiskAccessWords.title).font(RoomTokens.Typography.bodyStrong)
                Text(RoomFullDiskAccessWords.detail(access.step))
                    .font(RoomTokens.Typography.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if access.step == .some, let cantSee = RoomFullDiskAccessWords.cantSee(access.locked) {
                    Text(cantSee).font(RoomTokens.Typography.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if access.step == .reopen {
                Button(RoomFullDiskAccessWords.settings) { access.openSettings() }.roomLink(accent)
            }
            RoomFullDiskAccessButton()
        }
    }
}
#endif
