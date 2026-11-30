import RoomCore
import SwiftUI

/// The review in front of every Disk Map move: "Move 102 GB to Trash?", the folders with their real icons, and the
/// plain line that these are the person's own folders, not caches. Trash only; History keeps a receipt.
/// Return never confirms here (Cancel is the default); the move needs a click on Move to Trash.
struct RoomFolderReviewSheet: View {
    let review: RoomFolderTrashModel.Review
    let model: RoomFolderTrashModel
    /// Asked at the move, for what only the screen behind can know.
    var stillAllowed: () -> Bool = { true }
    let finished: (FolderTrashReceipt?) -> Void

    private enum Phase: Equatable { case reviewing, moving, outcome(FolderTrashReceipt?) }

    @State private var phase = Phase.reviewing
    /// Nil while Room is still looking inside what was ticked.
    @State private var cautions: [Set<FolderCaution>]?
    @State private var accepted = false
    @State private var changed = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: title)
                .font(RoomTokens.Screen2.sheetTitle)
                .tracking(-0.5)
                .monospacedDigit()
                .foregroundStyle(RoomTokens.Ink.graphite)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .font(RoomTokens.Typography.body)
                .foregroundStyle(RoomTokens.Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, RoomTokens.Space.tight)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(review.requests.enumerated()), id: \.offset) { index, request in
                        row(index: index, request: request)
                    }
                }
            }
            .frame(maxHeight: 240)
            .padding(.top, RoomTokens.Space.group)
            if !review.dropped.isEmpty, phase == .reviewing {
                Text(Self.droppedLine(review))
                    .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    .padding(.top, RoomTokens.Space.row)
            }
            if phase == .reviewing, !review.isBuildFolders {
                if cautions == nil {
                    Text("Checking what is inside…")
                        .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                        .padding(.top, RoomTokens.Space.row)
                } else if cautions?.contains(where: { !$0.isEmpty }) == true {
                    Toggle("I’ve read the warnings and want to move these", isOn: $accepted)
                        .toggleStyle(.checkbox)
                        .padding(.top, RoomTokens.Space.group)
                        .accessibilityIdentifier("RoomFolderReviewAccept")
                }
            }
            if changed {
                Text("Something changed since you ticked these. Close this and check them again.")
                    .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, RoomTokens.Space.row)
            }
            if let message = model.message, phase != .reviewing {
                Text(message).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, RoomTokens.Space.row)
            }
            HStack(spacing: RoomTokens.Space.row) {
                Spacer()
                if case .outcome(let receipt) = phase {
                    Button("Done") { close(receipt) }
                        .roomSecondary().keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") { dismiss() }
                        .roomSecondary().keyboardShortcut(.defaultAction)
                        .disabled(phase == .moving)
                    Button(phase == .moving ? "Moving to Trash" : "Move to Trash", action: move)
                        .roomPrimary(accent)
                        .disabled(phase != .reviewing || hide.masksNow || !model.canMove
                            || !Self.canMove(cautions: cautions, accepted: accepted))
                        .help(hide.masksNow ? "Show names to review folders before moving them." : "")
                        .accessibilityIdentifier("RoomFolderReviewMove")
                }
            }
            .padding(.top, RoomTokens.Space.group)
        }
        .font(RoomTokens.Typography.body)
        .padding(.horizontal, RoomTokens.Space.group + 8)
        .padding(.top, RoomTokens.Space.group + 8)
        .padding(.bottom, RoomTokens.Space.group + 2)
        .frame(width: RoomTokens.Screen2.sheetWidth + 60)
        .interactiveDismissDisabled(phase == .moving)
        .onExitCommand { if phase == .reviewing { dismiss() } }
        .task(id: review.id) { cautions = await model.cautions(for: review) }
    }

    /// Move waits for the look inside, and for the person to accept anything it found.
    static func canMove(cautions: [Set<FolderCaution>]?, accepted: Bool) -> Bool {
        guard let cautions else { return false }
        return accepted || cautions.allSatisfy(\.isEmpty)
    }

    static func droppedLine(_ review: RoomFolderTrashModel.Review) -> String {
        let noun = review.isBuildFolders ? ("folder", "folders") : ("item", "items")
        return review.dropped.count == 1 ? "1 ticked \(noun.0) could not be checked, so it is not in this review."
            : "\(review.dropped.count) ticked \(noun.1) could not be checked, so they are not in this review."
    }

    private var title: String {
        if case .outcome(let receipt) = phase {
            guard let receipt, receipt.movedCount > 0 else { return "Nothing moved" }
            return hide.masksNow ? "Moved to Trash" : "Moved \(RoomFormat.gb(receipt.movedBytes)) to Trash"
        }
        return RoomReviewWords.title(review.bytes, hidden: hide.masksNow)
    }

    private var subtitle: String {
        if case .outcome = phase { return "What could not move is where it was." }
        return RoomReviewWords.body(review.isBuildFolders ? .buildFolders : review.isFound ? .foundFolders : .ownFolders)
    }

    private func row(index: Int, request: FolderTrashRequest) -> some View {
        let item: FolderTrashItem? = if case .outcome(let receipt) = phase { receipt?.items[safe: index] } else { nil }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: RoomTokens.Space.row) {
                RoomThingIcon(path: request.url.path, fallback: .folder, size: RoomTokens.Screen2.iconSmall)
                RoomMaskable(review.names[index], kind: .name).lineLimit(1)
                Spacer(minLength: RoomTokens.Space.row)
                if let item, item.status != .trashed {
                    Text("Stayed").foregroundStyle(RoomTokens.Ink.secondary)
                }
                RoomMaskable(RoomFormat.gb(request.bytes)).foregroundStyle(RoomTokens.Ink.secondary)
            }
            if phase == .reviewing, let found = cautions, found.indices.contains(index) {
                ForEach(FolderCaution.allCases.filter(found[index].contains), id: \.self) { caution in
                    Label(caution.sentence, systemImage: "exclamationmark.triangle")
                        .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, RoomTokens.Screen2.iconSmall + RoomTokens.Space.row)
                }
            }
            if let message = item?.message, !hide.masksNow {
                Text(message).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    .padding(.leading, RoomTokens.Screen2.iconSmall + RoomTokens.Space.row)
            }
        }
        .frame(minHeight: 30)
        .accessibilityElement(children: .combine)
    }

    /// One submit only: the button disables and the sheet stays put until the move has finished.
    private func move() {
        guard phase == .reviewing, model.canMove, let cautions, Self.canMove(cautions: cautions, accepted: accepted) else { return }
        guard stillAllowed() else { changed = true; return }
        phase = .moving
        Task {
            let receipt = await model.move(review.accepting(cautions))
            if let receipt, receipt.failedCount == 0, !receipt.receiptWriteFailed, RoomFolderTrashModel.stranded(receipt) == nil {
                close(receipt)
            } else {
                phase = .outcome(receipt)
            }
        }
    }

    private func close(_ receipt: FolderTrashReceipt?) {
        finished(receipt)
        dismiss()
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
