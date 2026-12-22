#if ROOM_APP_STORE
import RoomCore
import SwiftUI

struct RoomStoreRestoreSheet: View {
    @Bindable var model: RoomViewModel
    let plan: RoomRestorePlan
    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            RoomSheetHeading(title: hide.isOn ? "Restore items?" : plan.count == 1 ? "Restore this item?" : "Restore \(plan.count) items?",
                subtitle: hide.isOn ? "Show names to review and restore." : "Original locations only. Nothing is replaced.")
            if !hide.isOn, case .caches(let items) = plan.items, items.count == 1, let item = items.first {
                Text(item.originalURL.lastPathComponent)
                    .font(RoomTokens.Typography.bodyStrong).lineLimit(2).truncationMode(.middle)
                    .help(item.originalURL.path)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
                    RoomStorePermissionSection(model: model, retry: { Task { await model.prepareStoreRestoreReview(plan) } })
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
                        guard !hide.isOn else { return }
                        await model.restore(plan: plan)
                        if model.lastStoreRestoreCompleted { dismiss() }
                    }
                }
                .roomPrimary(accent).keyboardShortcut(.defaultAction)
                .disabled(hide.isOn || !model.canRunStoreRestore(plan))
                .accessibilityIdentifier("RoomStoreRestoreButton")
            }
        }
        .font(RoomTokens.Typography.body)
        .padding(RoomTokens.Space.breath1)
        .frame(width: RoomTokens.Screen2.sheetWidth)
        .interactiveDismissDisabled(model.isWorking)
        .task(id: plan) { await model.prepareStoreRestoreReview(plan) }
        .onDisappear { model.discardStoreReview() }
    }

    private func note(_ text: String, color: Color = RoomTokens.Ink.secondary) -> some View {
        Text(text).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }
}

/// Put Back for items moved from the Disk Map: macOS is asked for each original folder, and for an item in Trash
/// only when its saved access no longer works.
struct RoomStoreFolderRestoreSheet: View {
    let model: RoomFolderTrashModel
    let plan: RoomRestorePlan
    var restored: (FolderTrashReceipt) -> Void = { _ in }
    @State private var outcome: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            RoomSheetHeading(title: hide.isOn ? "Restore items?" : plan.count == 1 ? "Restore this item?" : "Restore \(plan.count) items?",
                subtitle: hide.isOn ? "Show names to review and restore." : "Original locations only. Nothing is replaced.")
            if !hide.isOn, case .folders(let items) = plan.items, items.count == 1, let item = items.first {
                Text((item.originalPath as NSString).lastPathComponent)
                    .font(RoomTokens.Typography.bodyStrong).lineLimit(2).truncationMode(.middle)
                    .help(item.originalPath)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
                    RoomStorePermissionSection(model: model, retry: { model.prepareStoreRestore(plan) })
                    if !model.storeTrashPaths.isEmpty {
                        note("For items in Trash, choose only the item shown. Room doesn't need the whole Trash folder.")
                    }
                    if let message = RoomReviewPrivacy.error(outcome ?? model.message, hidden: hide.masksNow) {
                        note(message, color: RoomTokens.Status.critical)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: RoomTokens.Space.row) {
                if model.isMoving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.roomSecondary().keyboardShortcut(.cancelAction)
                    .disabled(model.isMoving)
                Button("Restore") {
                    Task {
                        guard !hide.isOn, let receipt = await model.restore(plan) else { return }
                        if receipt.restoredCount > 0 { restored(receipt) }
                        let said = RoomFolderTrashModel.restoreOutcome(receipt)
                        if said == "Put back" { dismiss() } else { outcome = said }
                    }
                }
                .roomPrimary(accent).keyboardShortcut(.defaultAction)
                .disabled(hide.isOn || outcome != nil || model.isMoving || model.isPreparingStoreReview || !model.storeAllowsRestore(plan))
                .accessibilityIdentifier("RoomStoreFolderRestoreButton")
            }
        }
        .font(RoomTokens.Typography.body)
        .padding(RoomTokens.Space.breath1)
        .frame(width: RoomTokens.Screen2.sheetWidth)
        .interactiveDismissDisabled(model.isMoving)
        .task(id: plan) { model.prepareStoreRestore(plan) }
        .onDisappear { model.discardStoreReview() }
    }

    private func note(_ text: String, color: Color = RoomTokens.Ink.secondary) -> some View {
        Text(text).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }
}

/// The folders macOS has to be asked for before anything in them can move.
struct RoomStorePermissionSection<Source: RoomStoreApprovalSource>: View {
    var model: Source
    let retry: () -> Void
    var canApprove: () -> Bool = { true }
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide

    var body: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                RoomListPart(title: "Folder access")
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
                let queue = RoomStoreGrantPlan.queue(locations: model.storeReviewLocations,
                                                     granted: model.storeGrantedPaths, hidden: hide.masksNow)
                Text(queue.progress)
                    .font(RoomTokens.Typography.captionNumeric).foregroundStyle(RoomTokens.Ink.secondary)
                    .accessibilityIdentifier("RoomApprovalProgress")
                if let next = queue.next { location(next) }
                else if model.storeReviewLocations.count == 1, let only = model.storeReviewLocations.first { location(only) }
                if model.storeReviewLocations.count > 1 {
                    DisclosureGroup("All locations") {
                        ForEach(model.storeReviewLocations, id: \.path) { url in
                            Label(url.path, systemImage: model.storeGrantedPaths.contains(url.path) ? "checkmark" : "folder")
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .font(RoomTokens.Typography.caption)
                }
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
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if model.storeGrantedPaths.contains(url.path) {
                Label("Allowed", systemImage: "checkmark")
                    .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary).fixedSize()
            } else {
                Button(model.storeTrashPaths.contains(url.path) ? "Allow item…" : "Allow next folder…") {
                    Task {
                        guard !hide.masksNow, canApprove(), model.storeReviewLocations.contains(url),
                              !model.storeGrantedPaths.contains(url.path) else { return }
                        await model.allowStoreReviewLocation(url)
                    }
                }
                .roomSecondary().fixedSize().disabled(hide.masksNow || model.isWorking || model.isScanning)
                .help(hide.masksNow ? "Show names to allow this folder." : "")
                .accessibilityLabel(details.allowLabel)
            }
        }
        .frame(minHeight: RoomTokens.Screen2.sheetRow)
    }
}
#endif
