import SwiftUI

struct RoomThumbnail: View {
    let url: URL?
    let size: CGFloat
    private let fallback: RoomGlyph
    @Environment(\.roomHide) private var hide
    @Environment(\.displayScale) private var displayScale
    @Environment(\.roomPreviewScan) private var scan
    @Environment(\.roomPreviewFileState) private var fileState
    @State private var loaded: Loaded?

    init(url: URL, size: CGFloat) {
        self.init(url: url, size: size, fallback: url.hasDirectoryPath ? .folder : .doc)
    }

    init(url: URL?, size: CGFloat = RoomTokens.Screen2.icon, fallback: RoomGlyph = .doc) {
        self.url = url
        self.size = size
        self.fallback = fallback
    }

    private struct Request: Equatable {
        let target: RoomPreviewTarget
        let pixels: Int
        let scan: RoomPreviewScan
        let fileState: RoomPreviewFileState?
    }

    private struct Loaded {
        let request: Request
        let result: RoomThumbnailService.Result
    }

    var body: some View {
        let pixels = min(512, max(1, (size * displayScale).rounded(.up)))
        let request = RoomPreviewTarget(url: url, hide: hide).map {
            Request(target: $0, pixels: Int(pixels), scan: scan, fileState: fileState)
        }
        let result = request == loaded?.request ? loaded?.result : nil
        Group {
            if let image = result?.image {
                Image(decorative: image, scale: displayScale)
                    .resizable().scaledToFit()
            } else {
                RoomQuietTile(glyph: result?.isFolder == true ? .folder : fallback, size: size)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: request) {
            loaded = nil
            guard let request else { return }
            let target = request.target
            let result = await RoomThumbnailService.shared.thumbnail(for: target.url, pixelSize: request.pixels,
                                                                      hide: hide, scope: target.scope)
            if !Task.isCancelled { loaded = Loaded(request: request, result: result) }
        }
    }
}
