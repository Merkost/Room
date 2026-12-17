import AppKit
import RoomCore
import SwiftUI

/// Receipts keep the original reading. A later sample can narrow the gap without crediting it to Room.
struct RoomShortfallView: View {
    let entry: RoomMakeRoomEntry
    let store: RoomMakeRoomStore?
    var insights: RoomInsightsModel?
    @Environment(\.roomDisk) private var disk
    @Environment(\.roomHide) private var hide
    @Environment(\.roomAccent) private var accent
    @State private var showsWhy = false
    @State private var latest: RoomCapacitySample?
    @State private var snapshots: Int?
    @State private var recheck = false

    private var reading: RoomCapacitySample? {
        if let disk, let device = disk.device, device == entry.volumeDevice, let at = insights?.diskCapacitySampledAt,
           at > (latest?.at ?? .distantPast) {
            return RoomCapacitySample(freeBytes: disk.freeBytes, device: device, at: at)
        }
        return latest
    }

    var body: some View {
        if let missing = RoomShortfall.missing(entry, latest: reading) {
            VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                HStack(alignment: .firstTextBaseline, spacing: RoomTokens.Space.row) {
                    Text(hide.masksNow ? "Less came back than left Trash" : RoomShortfall.headline(missing: missing, format: RoomFormat.gb))
                        .foregroundStyle(RoomTokens.Ink.secondary)
                    Button(showsWhy ? "Hide reasons" : "Why") { showsWhy.toggle() }
                        .roomLink(accent)
                        .accessibilityHint("Shows the usual reasons space does not come back")
                }
                if showsWhy {
                    #if !ROOM_APP_STORE
                    if !hide.masksNow, let store, let device = entry.volumeDevice, disk?.device == device {
                        RoomOpenFileCheck(store: store, id: entry.id, device: device)
                            .id(entry.id)
                    }
                    #endif
                    ForEach(RoomShortfall.reasons(snapshots: snapshots), id: \.self) { reason in
                        Text(reason).foregroundStyle(RoomTokens.Ink.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Button("Measure free space again") { recheck = true }
                        .roomLink(accent)
                        .disabled(recheck)
                        .task { snapshots = await RoomLocalSnapshots.session.value() }
                }
            }
            .font(RoomTokens.Typography.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .task(id: recheck) {
                guard recheck else { return }
                defer { recheck = false }
                await store?.checkNow()
                let sample = await RoomMakeRoomStore.readSample()
                guard !Task.isCancelled else { return }
                latest = sample
                insights?.refreshDiskCapacity()
            }
        }
    }
}

#if !ROOM_APP_STORE
/// Only foreground-capable apps can be offered for opening. Keep the running instance, not a reusable PID.
private struct RoomOpenFileCheck: View {
    let store: RoomMakeRoomStore
    let id: UUID
    let device: UInt64

    @Environment(\.roomAccent) private var accent
    @Environment(\.scenePhase) private var phase
    @State private var checking = false
    @State private var matches: [NSRunningApplication]?
    @State private var fileCount = 0

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            Button(checking ? "Checking…" : "Check open files") { checking = true }
                .roomLink(accent)
                .disabled(checking)
                .help("Look for deleted files on this receipt that a running app still has open.")
            if let matches, !checking {
                if matches.isEmpty {
                    Text("Room couldn’t verify an open file from this receipt.")
                } else {
                    Text(fileCount == 1 ? "One deleted file is still open." : "\(fileCount) deleted files are still open.")
                    ForEach(matches, id: \.processIdentifier) { app in
                        Button("Open \(app.localizedName ?? "app")") {
                            if !app.isTerminated { _ = app.activate() }
                            self.matches = nil
                        }
                        .roomLink(accent)
                    }
                    Text("Save your work before quitting, then measure again.")
                }
            }
        }
        .foregroundStyle(RoomTokens.Ink.secondary)
        .task(id: checking) {
            guard checking else { return }
            defer { checking = false }
            let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }
            let files = await RoomOpenFiles.check(pids: apps.map(\.processIdentifier), receipts: store.fileIdentities(for: id), device: device)
            guard !Task.isCancelled else { return }
            let holders = Set(files.flatMap(\.holders))
            let running = apps.filter { holders.contains($0.processIdentifier) && !$0.isTerminated }
            let live = Set(running.map(\.processIdentifier))
            fileCount = files.filter { !$0.holders.isDisjoint(with: live) }.count
            matches = running
        }
        .onChange(of: phase) { _, next in if next != .active { matches = nil } }
    }
}
#endif
