import AppKit
import RoomCore
import SwiftUI

/// Only Finder can remove a download. Recheck the same copy just before revealing
/// it and honour Hide even if it changed while File Provider was responding.
enum RoomCloudHandoff {
    typealias File = CloudDownloadFinder.File
    typealias Check = @Sendable (File) async -> Bool
    enum Outcome { case shown, changed, cancelled }

    static func open(_ file: File, allowed: () -> Bool,
                     check: Check = CloudDownloadFinder.stillRemovable,
                     reveal: (URL) -> Void) async -> Outcome {
        guard !Task.isCancelled, allowed() else { return .cancelled }
        let current = await check(file)
        guard !Task.isCancelled, allowed() else { return .cancelled }
        guard current else { return .changed }
        reveal(file.url)
        return .shown
    }
}

/// What iCloud downloads were found, for a view that offers them. `roomCloudSearch` does the looking.
@Observable @MainActor
final class RoomCloudSearch {
    fileprivate(set) var found: CloudDownloadFinder.Result?
    fileprivate var revision = 0
    fileprivate var openedFinder = false

    #if DEBUG
    /// Screenshot fixture only: found without looking.
    static var debugFound: CloudDownloadFinder.Result?
    #endif

    /// Nothing to offer isn't offered.
    var offer: CloudDownloadFinder.Result? { found.flatMap { $0.files.isEmpty ? nil : $0 } }
}

private struct RoomCloudSearching: ViewModifier {
    let search: RoomCloudSearch
    let drive: URL?
    @Environment(\.roomHide) private var hide

    private struct Request: Equatable {
        let drive: URL
        let revision: Int
    }

    private var request: Request? {
        guard let drive, !hide.isOn else { return nil }
        return Request(drive: drive, revision: search.revision)
    }

    func body(content: Content) -> some View {
        content
            .task(id: request) {
                search.found = nil
                guard let request else { return }
                #if DEBUG
                if let sample = RoomCloudSearch.debugFound { search.found = sample; return }
                #endif
                let found = await CloudDownloadFinder.find(in: request.drive)
                if !Task.isCancelled, !RoomHideControl.shared.state.isOn { search.found = found }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if search.openedFinder {
                    search.openedFinder = false
                    search.revision += 1
                }
            }
    }
}

extension View {
    /// Looks through `drive` while there is one, and again once the person comes back from Finder.
    func roomCloudSearch(_ search: RoomCloudSearch, in drive: URL?) -> some View {
        modifier(RoomCloudSearching(search: search, drive: drive))
    }
}

/// Finder can drop local copies iCloud already holds. The link opens the list of them.
struct RoomCloudLink: View {
    let search: RoomCloudSearch
    let title: String
    let identifier: String
    @Environment(\.roomAccent) private var accent
    @State private var shows = false

    var body: some View {
        if let offer = search.offer {
            Button(title) { shows = true }
                .roomLink(accent)
                .help("These files stay in iCloud. Finder removes only the copy on this Mac.")
                .accessibilityIdentifier(identifier)
                .popover(isPresented: $shows) {
                    RoomCloudDownloads(result: offer, reveal: { url in
                        shows = false
                        search.openedFinder = true
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }, refresh: { search.revision += 1 })
                }
        }
    }
}

struct RoomCloudDownloads: View {
    let result: CloudDownloadFinder.Result
    var check: RoomCloudHandoff.Check = CloudDownloadFinder.stillRemovable
    var reveal: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    let refresh: () -> Void
    @Environment(\.roomHide) private var hide
    @Environment(\.roomAccent) private var accent
    @State private var checking: CloudDownloadFinder.File?
    @State private var changed = false

    static func line(_ result: CloudDownloadFinder.Result) -> String {
        "\(result.partial ? "≥ " : "")\(RoomFormat.gb(result.bytes)) in iCloud downloads"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            if !hide.isOn {
                HStack {
                    Text("iCloud downloads").font(RoomTokens.Typography.bodyStrong)
                    Spacer()
                    if !changed {
                        RoomMaskable((result.partial ? "≥ " : "") + RoomFormat.gb(result.bytes))
                            .font(RoomTokens.Typography.captionNumeric)
                    }
                }
                if changed {
                    HStack {
                        Text("Downloads changed.").foregroundStyle(RoomTokens.Ink.secondary)
                        Spacer()
                        Button("Check again", action: refresh)
                            .roomLink(accent)
                            .accessibilityIdentifier("RoomCloudRetry")
                    }
                    .font(RoomTokens.Typography.caption)
                } else {
                    Text("In Finder, Control-click and choose Remove Download. Your file stays in iCloud.")
                        .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(result.files) { file in row(file) }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: CGFloat(min(result.files.count, 7)) * RoomTokens.Control.height)
                }
            }
        }
        .padding(RoomTokens.Space.group)
        .frame(width: 340)
        .task(id: checking) {
            guard let file = checking else { return }
            let outcome = await RoomCloudHandoff.open(file, allowed: {
                !RoomHideControl.shared.state.isOn && !hide.isOn && checking == file
            }, check: check, reveal: reveal)
            guard !Task.isCancelled, checking == file else { return }
            checking = nil
            if outcome == .changed {
                changed = true
                AccessibilityNotification.Announcement("Downloads changed. Check again.").post()
            }
        }
    }

    private func row(_ file: CloudDownloadFinder.File) -> some View {
        Button { checking = file } label: {
            HStack {
                RoomMaskable(file.name, kind: .name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: RoomTokens.Space.row)
                RoomMaskable(RoomFormat.gb(file.bytes)).font(RoomTokens.Typography.captionNumeric).fixedSize()
                if checking == file {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                } else {
                    Image(systemName: "arrow.up.forward").accessibilityHidden(true)
                }
            }
            .frame(height: RoomTokens.Control.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(hide.isOn || checking != nil)
        .help(hide.isOn ? "" : file.url.path)
        .accessibilityLabel(hide.isOn ? "iCloud file, name hidden" : "\(file.name), in iCloud, downloaded")
        .accessibilityValue(hide.isOn ? "size hidden" : RoomFormat.gb(file.bytes))
        .accessibilityHint("Shows it in Finder")
    }
}
