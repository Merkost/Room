import SwiftUI

struct RoomThumbnail: View {
    let url: URL?
    private let bounds: CGSize
    private let pixelLimit: CGFloat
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
        bounds = CGSize(width: size, height: size)
        pixelLimit = 512
        self.fallback = fallback
    }

    init(url: URL, bounds: CGSize) {
        self.url = url
        self.bounds = bounds
        pixelLimit = CGFloat(RoomThumbnailService.maximumPixelSize)
        fallback = .doc
    }

    nonisolated static func pixelSize(for bounds: CGSize, scale: CGFloat, limit: CGFloat) -> Int {
        Int(min(limit, max(1, (max(bounds.width, bounds.height) * scale).rounded(.up))))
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
        let pixels = Self.pixelSize(for: bounds, scale: displayScale, limit: pixelLimit)
        let request = RoomPreviewTarget(url: url, hide: hide).map {
            Request(target: $0, pixels: pixels, scan: scan, fileState: fileState)
        }
        let result = request == loaded?.request ? loaded?.result : nil
        Group {
            if let image = result?.image {
                Image(decorative: image, scale: displayScale)
                    .resizable().scaledToFit()
            } else {
                RoomQuietTile(glyph: result?.isFolder == true ? .folder : fallback, size: min(bounds.width, bounds.height))
            }
        }
        .frame(width: bounds.width, height: bounds.height)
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
