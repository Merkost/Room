#if ROOM_APP_STORE
import SwiftUI

struct RoomStoreRestoreSheet: View {
    @Bindable var model: RoomViewModel
    let record: RoomActivity
    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            RoomSheetHeading(title: "Restore this?",
                subtitle: "Items return to their original folders. Nothing there is replaced.")
            ScrollView {
                VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
                    RoomStorePermissionSection(model: model, retry: { Task { await model.prepareStoreRestoreReview(record) } })
                    if model.storeReviewLocations.isEmpty && !model.isPreparingStoreReview {
                        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                            note("Room may have lost access to the original folder. Choose it, then check again.")
                            Button("Choose original folder…") { model.chooseStoreFolder() }
                                .roomLink(accent).disabled(model.isWorking || model.isScanning)
                        }
                    }
                    if !model.storeTrashPaths.isEmpty {
                        note("For items in Trash, choose only the item shown. Room doesn't need the whole Trash folder.")
                    }
                    if let message = RoomReviewPrivacy.error(model.errorMessage, hidden: hide.masksNow) {
                        note(message, color: RoomTokens.Status.critical)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: RoomTokens.Space.row) {
                if model.isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.roomSecondary().keyboardShortcut(.cancelAction)
                    .disabled(model.isWorking)
                Button("Restore") {
                    Task {
                        await model.restore(record: record)
                        if model.lastStoreRestoreCompleted { dismiss() }
                    }
                }
                .roomPrimary(accent).keyboardShortcut(.defaultAction)
                .disabled(!model.canRunStoreRestore)
                .accessibilityIdentifier("RoomStoreRestoreButton")
            }
        }
        .font(RoomTokens.Typography.body)
        .padding(RoomTokens.Space.breath1)
        .frame(width: RoomTokens.Screen2.sheetWidth)
        .interactiveDismissDisabled(model.isWorking)
        .task(id: record.id) { await model.prepareStoreRestoreReview(record) }
        .onDisappear { model.discardStoreReview() }
    }

    private func note(_ text: String, color: Color = RoomTokens.Ink.secondary) -> some View {
        Text(text).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }
}

/// The folders macOS has to be asked for before anything in them can move.
struct RoomStorePermissionSection: View {
    @Bindable var model: RoomViewModel
    let retry: () -> Void
    var canApprove: () -> Bool = { true }
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                RoomListPart(title: "Allow these folders")
                Text("For this review only. Allowing a folder moves nothing.")
                    .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.isPreparingStoreReview {
                ProgressView("Checking…").controlSize(.small)
            } else if hide.masksNow, !model.storeReviewLocations.isEmpty {
                let allowed = model.storeReviewLocations.allSatisfy { model.storeGrantedPaths.contains($0.path) }
                Text(allowed ? "Folders allowed for this review." : "Show names to allow these folders.")
                    .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.storeReviewLocations.isEmpty {
                Button("Check again", action: retry).roomLink(accent)
                    .disabled(model.isWorking || model.isScanning)
                    .accessibilityIdentifier("RoomStoreReviewAgainButton")
            } else {
                ForEach(model.storeReviewLocations, id: \.path) { location($0) }
            }
        }
    }

    private func location(_ url: URL) -> some View {
        let details = RoomReviewPrivacy.Permission(url, inTrash: model.storeTrashPaths.contains(url.path),
                                                   hidden: hide.masksNow)
        return HStack(spacing: RoomTokens.Space.row) {
            VStack(alignment: .leading, spacing: 1) {
                RoomMaskable(url.lastPathComponent, kind: .name).lineLimit(1).truncationMode(.middle)
                if let path = details.path {
                    Text(path)
                        .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                        .lineLimit(2).truncationMode(.middle)
                        .textSelection(.enabled).help(url.path)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if model.storeGrantedPaths.contains(url.path) {
                Label("Allowed", systemImage: "checkmark")
                    .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary).fixedSize()
            } else {
                Button("Allow…") {
                    Task { if !hide.masksNow && canApprove() { await model.allowStoreReviewLocation(url) } }
                }
                .roomSecondary(.regular).disabled(hide.masksNow || model.isWorking || model.isScanning)
                .help(hide.masksNow ? "Show names to allow this folder." : "")
                .accessibilityLabel(details.allowLabel)
            }
        }
        .frame(minHeight: RoomTokens.Screen2.sheetRow)
    }
}
#endif
