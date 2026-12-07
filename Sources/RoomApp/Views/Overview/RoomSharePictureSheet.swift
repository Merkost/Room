import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct RoomSharePictureSheet: View {
    let picture: RoomSharePicture
    let date: Date

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide
    @State private var preview: CGImage?
    @State private var png: RoomSharePicturePNG?
    @State private var savePanel: NSSavePanel?
    @State private var failureMessage: String?

    private typealias T = RoomTokens.SharePicture

    private var artwork: RoomSharePictureArtwork {
        RoomSharePictureArtwork(picture: picture, date: date, scheme: scheme, contrast: contrast, locale: locale)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            RoomSheetHeading(title: RoomCommandBar.Action.sharePicture.title, subtitle: "A picture of your storage, without names.")
            if !hide.isOn {
                ZStack {
                    if let preview {
                        Image(decorative: preview, scale: T.scale)
                            .resizable()
                    } else {
                        ProgressView().controlSize(.small).accessibilityLabel("Preparing picture")
                    }
                }
                .frame(width: T.sheetWidth - RoomTokens.Space.breath1 * 2,
                       height: (T.sheetWidth - RoomTokens.Space.breath1 * 2) * T.size.height / T.size.width)
                .background(RoomTokens.Surface.group)
                .clipShape(.rect(cornerRadius: T.roomRadius))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(preview == nil ? "Preparing picture" : pictureDescription)
            }
            HStack(spacing: RoomTokens.Space.row) {
                Button("Done") { dismiss() }.roomSecondary().keyboardShortcut(.cancelAction)
                Spacer()
                if !hide.isOn {
                    Button("Save…", action: save).roomSecondary().disabled(png == nil || savePanel != nil)
                    Group {
                        if let png {
                            ShareLink(item: png, preview: SharePreview("Room")) { shareLabel }
                        } else {
                            Button {} label: { shareLabel }.disabled(true)
                        }
                    }
                    .roomPrimary(accent)
                }
            }
        }
        .padding(RoomTokens.Space.breath1)
        .frame(width: T.sheetWidth)
        .background(RoomTokens.Surface.canvas)
        .task(id: RenderSettings(scheme: scheme, contrast: contrast, locale: locale, hidden: hide.isOn)) {
            png = nil
            preview = nil
            guard !hide.isOn else { return }
            guard let image = artwork.rasterize() else {
                failureMessage = "The picture couldn’t be prepared."
                return
            }
            preview = image
            let encoded = await RoomSharePicturePNG.encode(image)
            guard !Task.isCancelled else { return }
            png = encoded
            if encoded == nil { failureMessage = "The picture couldn’t be prepared." }
        }
        .onChange(of: hide.isOn) { _, hidden in if hidden { savePanel?.cancel(nil); dismiss() } }
        .onDisappear { savePanel?.cancel(nil) }
        .alert("Picture unavailable", isPresented: Binding(get: { failureMessage != nil }, set: { if !$0 { failureMessage = nil } })) {
            Button("OK", role: .cancel) { failureMessage = nil }
        } message: {
            Text(failureMessage ?? "")
        }
    }

    private var shareLabel: some View { Label("Share", systemImage: "square.and.arrow.up") }

    private func save() {
        guard let png, !hide.isOn, savePanel == nil else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Room.png"
        savePanel = panel
        let completion: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            savePanel = nil
            guard response == .OK, let url = panel.url else { return }
            Task {
                defer { url.stopAccessingSecurityScopedResource() }
                guard !RoomHideControl.shared.state.isOn else { return }
                do { try await png.saveNewFile(to: url) }
                catch let failure as CocoaError where failure.code == .fileWriteFileExists {
                    failureMessage = "A file with that name already exists. Choose another name."
                } catch {
                    failureMessage = "The picture couldn’t be saved."
                }
            }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: completion) }
        else { panel.begin(completionHandler: completion) }
    }

    private var pictureDescription: String {
        let free = RoomFormat.gb(picture.freeBytes, hero: true, locale: locale)
        let used = RoomFormat.gb(picture.usedBytes, hero: false, locale: locale)
        let kinds = picture.legend.map(picture.title).formatted(.list(type: .and))
        return "\(free) free, \(used) used. The map shows \(kinds). \(artwork.dotScaleCaption)."
    }

    private struct RenderSettings: Equatable {
        let scheme: ColorScheme
        let contrast: ColorSchemeContrast
        let locale: Locale
        let hidden: Bool
    }
}
