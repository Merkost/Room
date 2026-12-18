import AppKit
import RoomCore
import SwiftUI

/// The largest iCloud Drive downloads Finder can remove while iCloud keeps the file.
/// Room only shows them; Finder's Remove Download does the rest.
struct RoomCloudDownloads: View {
    let result: CloudDownloadFinder.Result
    @Environment(\.roomHide) private var hide

    static func line(_ result: CloudDownloadFinder.Result) -> String {
        "\(result.partial ? "≥ " : "")\(RoomFormat.gb(result.bytes)) of iCloud downloads can go"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                if !result.files.isEmpty {
                    HStack {
                        Text("Downloaded from iCloud").font(RoomTokens.Typography.bodyStrong)
                        Spacer()
                        RoomMaskable((result.partial ? "≥ " : "") + RoomFormat.gb(result.bytes))
                            .font(RoomTokens.Typography.captionNumeric)
                    }
                    Text("In Finder, Control-click and choose Remove Download. Each file stays in iCloud.")
                        .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(result.files) { file in
                        Button { NSWorkspace.shared.activateFileViewerSelecting([file.url]) } label: {
                            HStack {
                                RoomMaskable(file.name, kind: .name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                RoomMaskable(RoomFormat.gb(file.bytes)).font(RoomTokens.Typography.captionNumeric)
                                Image(systemName: "arrow.up.forward").accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(hide.masksNow)
                        .help(hide.masksNow ? "" : file.url.path)
                        .accessibilityLabel(hide.masksNow ? "iCloud file, name hidden" : "\(file.name), in iCloud, downloaded")
                        .accessibilityValue(hide.masksNow ? "size hidden" : RoomFormat.gb(file.bytes))
                        .accessibilityHint("Shows it in Finder")
                    }
                }
        }
        .padding(RoomTokens.Space.group)
        .frame(width: 340)
    }
}
