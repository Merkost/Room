import AppKit
import SwiftUI

@MainActor
struct RoomAboutSettingsView: View {
    @Environment(\.roomHide) private var hide
    private var hidden: Bool { hide.masksNow }
    @Bindable var model: RoomViewModel
    @Bindable var insights: RoomInsightsModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.roomMotion) private var motion
    @Environment(\.roomAccent) private var accent
    private let information = RoomAboutInformation()
    private let links = RoomAppLinks()
    #if !ROOM_APP_STORE
    private let updater = RoomUpdater.shared
    #endif

    private var version: String {
        #if ROOM_APP_STORE
        information.versionLabel + " · Mac App Store edition"
        #else
        information.versionLabel
        #endif
    }

    var body: some View {
        let madeRoom = model.makeRoomStore?.summary.header(format: { RoomCachesVisibility.bytes($0, hidden: hidden) },
            month: { $0.formatted(.dateTime.month(.wide).year()) })
        Form {
            Section {
                HStack(alignment: .top, spacing: RoomTokens.Space.breath1) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: RoomTokens.Settings.appIconSize, height: RoomTokens.Settings.appIconSize)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
                        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                            Text("Room").font(RoomTokens.Screen2.headlineCompact).foregroundStyle(RoomTokens.Ink.graphite)
                                .accessibilityAddTraits(.isHeader)
                            Text(version).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                                .lineLimit(1)
                                .accessibilityIdentifier("RoomAboutVersion")
                        }
                        Link(destination: links.website) {
                            HStack(spacing: RoomTokens.Space.row) {
                                Text("room.merkost.dev").font(RoomTokens.Typography.bodyStrong)
                                Image(systemName: "arrow.up.right")
                                    .font(RoomTokens.Typography.caption)
                                    .accessibilityHidden(true)
                            }
                        }
                        .accessibilityIdentifier("RoomAboutWebsite")
                        HStack(spacing: RoomTokens.Space.inner) {
                            Link("GitHub", destination: links.sourceCode)
                                .accessibilityIdentifier("RoomAboutGitHub")
                            if let support = links.support {
                                Link("Support", destination: support)
                                    .accessibilityIdentifier("RoomSupportLink")
                            }
                            if let privacy = links.privacy {
                                Link("Privacy", destination: privacy)
                                    .accessibilityIdentifier("RoomPrivacyLink")
                            }
                        }
                        .font(RoomTokens.Typography.caption)
                    }
                    .foregroundStyle(accent.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if let summary = madeRoom {
                Section {
                    RoomMaskable(summary).font(RoomTokens.Typography.caption)
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .transition(.opacity)
            }

            #if !ROOM_APP_STORE
            if updater.isAvailable { updates }
            #endif

            Section {
                Button("See the welcome again") {
                    insights.requestedWelcome = true
                    openWindow(id: "room")
                    NSApp.activate()
                }
                .buttonStyle(.plain).foregroundStyle(accent.text)
                .accessibilityIdentifier("RoomReplayOnboarding")
            }
        }
        .tint(accent.text)
        .formStyle(.grouped).scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .animation(motion.animation(RoomTokens.Motion.standard), value: madeRoom != nil)
        .modifier(RoomHideRoot())
        .task { await model.refreshHistory() }
    }

    #if !ROOM_APP_STORE
    private var updates: some View {
        Section("Updates") {
            Toggle(isOn: Binding(get: { updater.checksAutomatically }, set: { updater.setChecksAutomatically($0) })) {
                Text("Check for updates automatically")
                Text("Asks GitHub once a day.")
            }
            .accessibilityIdentifier("RoomUpdatesCheck")
            if updater.checksAutomatically {
                Toggle("Install them automatically",
                       isOn: Binding(get: { updater.installsAutomatically }, set: { updater.setInstallsAutomatically($0) }))
                    .accessibilityIdentifier("RoomUpdatesInstall")
            }
            Button("Check for Updates…") { updater.check() }
                .buttonStyle(.plain).foregroundStyle(accent.text)
                .disabled(!updater.canCheck)
                .accessibilityIdentifier("RoomUpdatesCheckNow")
        }
    }
    #endif
}
