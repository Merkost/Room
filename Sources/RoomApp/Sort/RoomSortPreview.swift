import Darwin
import RoomCore
import SwiftUI

struct RoomSortPreview: View {
    let item: RoomSortItem
    let size: CGSize
    let home: URL
    var radius = RoomTokens.Screen2.planRadius
    @Environment(\.roomHide) private var hide
    @State private var files: [URL] = []

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        let folder = hide.isOn || !item.isDirectory ? nil : item.url
        ZStack {
            shape.fill(RoomTokens.Surface.tile)
            if !hide.isOn {
                if item.isDirectory {
                    folderContents
                } else if let url = item.previewURL(hide: hide) {
                    let inset = RoomTokens.Sort.previewInset
                    RoomThumbnail(url: url, bounds: CGSize(width: max(1, size.width - 2 * inset),
                                                          height: max(1, size.height - 2 * inset)))
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(RoomTokens.Surface.line2) }
        .task(id: folder) {
            files = []
            guard let folder else { return }
            let scope = RoomFileAccess.shared.scope(for: folder)
            let search = Task.detached(priority: .utility) { [home] in
                RoomSortFolderPreviews.largest(in: folder, home: home, scope: scope)
            }
            let found = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
            if !Task.isCancelled { files = found }
        }
        .accessibilityHidden(true)
    }

    private var folderContents: some View {
        VStack(spacing: RoomTokens.Space.row) {
            let tile = min(RoomTokens.Sort.folderTile, max(1, (size.height - RoomTokens.Sort.folderCaptionSpace) / 2))
            if files.isEmpty {
                RoomQuietTile(glyph: .folder, size: tile)
            } else {
                ForEach(0..<((files.count + 2) / 3), id: \.self) { row in
                    HStack(spacing: RoomTokens.Space.inner) {
                        ForEach(files.dropFirst(row * 3).prefix(3), id: \.self) { url in RoomThumbnail(url: url, size: tile) }
                    }
                }
            }
            RoomMaskable(item.fileCount == 1 ? "A folder of 1 file" : "A folder of \(item.fileCount.formatted()) files")
                .font(RoomTokens.Typography.caption)
                .foregroundStyle(RoomTokens.Ink.secondary)
        }
    }
}

private nonisolated enum RoomSortFolderPreviews {
    static func largest(in folder: URL, home: URL, scope: URL?) -> [URL] {
        let held = scope?.startAccessingSecurityScopedResource() == true
        defer { if held { scope?.stopAccessingSecurityScopedResource() } }
        return (try? withoutDatalessMaterialization { localLargest(in: folder, home: home) }) ?? []
    }

    private static func localLargest(in folder: URL, home: URL) -> [URL] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .totalFileAllocatedSizeKey]
        guard let info = localSortMetadata(folder, under: home), info.st_mode & S_IFMT == S_IFDIR,
              let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }

        var largest: [(url: URL, bytes: Int)] = []
        for (index, entry) in walk.enumerated() {
            guard !Task.isCancelled else { return [] }
            guard index < 50_000 else { break }
            guard let url = entry as? URL, let values = try? url.resourceValues(forKeys: keys) else { continue }
            if values.isDirectory == true, !localDirectory(url) { walk.skipDescendants() }
            guard values.isRegularFile == true, let bytes = values.totalFileAllocatedSize,
                  largest.count < 6 || bytes >= largest[5].bytes,
                  RoomPreviewEligibility.canRead(url) else { continue }
            largest.append((url, bytes))
            largest.sort { $0.bytes == $1.bytes ? $0.url.path < $1.url.path : $0.bytes > $1.bytes }
            if largest.count > 6 { largest.removeLast() }
        }
        return largest.map(\.url)
    }

    private static func localDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            && info.st_flags & UInt32(SF_DATALESS) == 0
    }
}
