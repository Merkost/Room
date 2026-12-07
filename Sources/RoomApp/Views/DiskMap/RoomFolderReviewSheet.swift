import RoomCore
import SwiftUI

/// Caches that go in the same review as files and folders. Their own engine moves them.
struct RoomReviewedCaches {
    nonisolated struct Row: Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        let url: URL?
        let bytes: Int64
        let candidates: [RoomCleanupCandidate]
    }

    let rows: [Row]
    /// Moves them and says how much went.
    let move: () async -> Int64?
    var bytes: Int64 { rows.reduce(0) { $0 + $1.bytes } }
}

/// The review in front of every Disk Map move: "Move 102 GB to Trash?", previews of the chosen files, and the
/// plain line that these are the person's own folders, not caches. Trash only; History keeps a receipt.
/// Return never confirms here (Cancel is the default); the move needs a click on Move to Trash.
struct RoomFolderReviewSheet: View {
    let review: RoomFolderTrashModel.Review
    let model: RoomFolderTrashModel
    var caches: RoomReviewedCaches? = nil
    var plan: RoomPlannedFolderReview? = nil
    /// Asked at the move, for what only the screen behind can know.
    var stillAllowed: () -> Bool = { true }
    let finished: (FolderTrashReceipt?) -> Void

    private enum Phase: Equatable { case reviewing, moving, outcome(FolderTrashReceipt?) }
    private struct GainSelection: Equatable {
        let reviewID: UUID
        let caches: [RoomReviewedCaches.Row]
    }

    @State private var phase = Phase.reviewing
    /// Nil while Room is still looking inside what was ticked.
    @State private var cautions: [Set<FolderCaution>]?
    @State private var measurement: (GainSelection, RoomReviewReclaim)?
    @State private var snapshots = RoomLocalSnapshots()
    @State private var accepted = false
    @State private var changed = false
    @State private var movedCaches: Int64 = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomDisk) private var disk
    @Environment(\.roomHide) private var hide
    #if DEBUG
    @Environment(\.roomReviewFixtureMeasurement) private var fixtureMeasurement
    #endif

    var body: some View {
        let selection = phase == .reviewing && !hide.masksNow
            ? GainSelection(reviewID: review.id, caches: caches?.rows ?? []) : nil
        let reclaim = measurement.flatMap { $0.0 == selection ? $0.1 : nil } ?? .empty
        let gain = RoomReviewGain.disk(disk, bytes: bytes, hidden: hide.masksNow, onDisk: reclaim.onDisk)
        VStack(alignment: .leading, spacing: 0) {
            RoomSheetHeading(title: title, subtitle: subtitle)
            if let gain {
                RoomReviewGain(disk: gain, reclaim: reclaim).padding(.top, RoomTokens.Space.group)
            }
            if let summary = reclaim.summary {
                RoomReclaimCaption(summary).padding(.top, RoomTokens.Space.tight)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    let (own, rebuilt) = parts
                    let cacheRows = caches?.rows ?? []
                    let parents = repeatedNameParents(including: cacheRows)
                    if hasParts { part("May be your only copy") }
                    ForEach(own, id: \.self) { row(index: $0, request: review.requests[$0], parent: parents[$0], note: reclaim.rowNotes[.folder($0)]) }
                    if hasParts { part("Your apps and tools make these again").padding(.top, RoomTokens.Space.row) }
                    ForEach(rebuilt, id: \.self) { row(index: $0, request: review.requests[$0], parent: parents[$0], note: reclaim.rowNotes[.folder($0)]) }
                    ForEach(Array(cacheRows.enumerated()), id: \.element.id) { index, row in
                        cacheRow(row, parent: parents[review.names.count + index], note: reclaim.rowNotes[.cache(row.id)])
                    }
                }
            }
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)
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
            if let message = RoomReviewPrivacy.error(model.message, hidden: hide.masksNow), phase != .reviewing {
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
                    Button(phase == .moving ? "Moving to Trash" : moveTitle, action: move)
                        .roomPrimary(accent)
                        .disabled(phase != .reviewing || isEmpty || hide.masksNow || !model.canMove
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
        .task(id: review.id) {
            let found = await model.cautions(for: review)
            if !Task.isCancelled { cautions = found }
        }
        .task(id: selection, priority: .utility) {
            guard !Task.isCancelled else { return }
            measurement = nil
            guard let selection else { return }
            #if DEBUG
            if let fixtureMeasurement {
                measurement = (selection, fixtureMeasurement)
                return
            }
            #endif
            let scopes = RoomFileAccess.shared.folders.map(\.url)
            let count = await snapshots.value()
            guard !Task.isCancelled else { return }
            let result = await RoomReclaimCache.shared.review(folders: review.requests, caches: selection.caches,
                                                            scopes: scopes, snapshots: count)
            if !Task.isCancelled { measurement = (selection, result) }
        }
    }

    /// The person's own things, then what comes back by itself.
    private var parts: (own: [Int], rebuilt: [Int]) {
        let all = Array(review.requests.indices)
        return (all.filter { review.requests[$0].project == nil }, all.filter { review.requests[$0].project != nil })
    }

    private var hasParts: Bool { !parts.own.isEmpty && (!parts.rebuilt.isEmpty || caches != nil) }

    private func repeatedNameParents(including cacheRows: [RoomReviewedCaches.Row]) -> [URL?] {
        guard !cacheRows.isEmpty else { return review.repeatedNameParents }
        let folderNames: [(String, URL?)] = zip(review.names, review.requests).map { ($0, $1.url.deletingLastPathComponent()) }
        let cacheNames = cacheRows.map { ($0.name, $0.url?.deletingLastPathComponent()) }
        return RoomReviewNames.parents(for: folderNames + cacheNames)
    }

    private func part(_ title: String) -> some View {
        Text(title).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
            .frame(minHeight: 24).accessibilityAddTraits(.isHeader)
    }

    private var bytes: Int64 { review.bytes + (caches?.bytes ?? 0) }

    private var isEmpty: Bool { review.requests.isEmpty && caches == nil }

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
            let moved = (receipt?.movedBytes ?? 0) + movedCaches
            guard receipt?.movedCount ?? 0 > 0 || movedCaches > 0 else { return "Nothing moved" }
            return hide.masksNow ? "Moved to Trash" : "Moved \(RoomFormat.gb(moved)) to Trash"
        }
        if isEmpty { return "Nothing to move" }
        return RoomReviewWords.title(bytes, hidden: hide.masksNow)
    }

    private var subtitle: String {
        if case .outcome = phase { return "What could not move is where it was." }
        if review.isCleanUp || caches != nil {
            return RoomReviewWords.body(.cleanUp, comesBack: parts.own.isEmpty, named: hasParts)
        }
        return RoomReviewWords.body(review.isBuildFolders ? .buildFolders : review.isFound ? .foundFolders : .ownFolders)
    }

    private var moveTitle: String {
        isEmpty || hide.masksNow ? "Move to Trash" : "Move \(RoomFormat.gb(bytes)) to Trash"
    }

    private func cacheRow(_ row: RoomReviewedCaches.Row, parent: URL?, note: String?) -> some View {
        let url = phase == .reviewing ? row.url : nil
        return VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            HStack(spacing: RoomTokens.Space.row) {
                RoomThumbnail(url: url, size: RoomTokens.Screen2.iconSmall, fallback: row.url?.hasDirectoryPath == true ? .folder : .box)
                VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                    RoomMaskable(row.name, kind: .name).lineLimit(1)
                    if let parent { RoomReviewParent(parent: parent) }
                }
                Spacer(minLength: RoomTokens.Space.row)
                RoomMaskable(RoomFormat.gb(row.bytes)).foregroundStyle(RoomTokens.Ink.secondary)
            }
            if let note {
                RoomReclaimCaption(note).padding(.leading, RoomTokens.Screen2.iconSmall + RoomTokens.Space.row)
            }
        }
        .frame(minHeight: 30)
        .accessibilityElement(children: .combine)
        .roomQuickLook(url, focusRow: true) { EmptyView() }
    }

    private func row(index: Int, request: FolderTrashRequest, parent: URL?, note: String?) -> some View {
        let item: FolderTrashItem? = if case .outcome(let receipt) = phase { receipt?.items[safe: index] } else { nil }
        let isFolder = request.project != nil || request.url.hasDirectoryPath
        let url = phase == .reviewing && !isFolder ? request.url : nil
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: RoomTokens.Space.row) {
                RoomThumbnail(url: url, size: RoomTokens.Screen2.iconSmall, fallback: isFolder ? .folder : .doc)
                VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                    RoomMaskable(review.names[index], kind: .name).lineLimit(1)
                    if let parent { RoomReviewParent(parent: parent) }
                }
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
            if let note {
                RoomReclaimCaption(note).padding(.leading, RoomTokens.Screen2.iconSmall + RoomTokens.Space.row)
            }
            if let message = item?.message, !hide.masksNow {
                Text(message).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    .padding(.leading, RoomTokens.Screen2.iconSmall + RoomTokens.Space.row)
            }
        }
        .frame(minHeight: 30)
        .accessibilityElement(children: .combine)
        .roomQuickLook(url, focusRow: true) { EmptyView() }
    }

    /// One submit only: the button disables and the sheet stays put until the move has finished.
    private func move() {
        guard phase == .reviewing, model.canMove, let cautions, Self.canMove(cautions: cautions, accepted: accepted) else { return }
        guard stillAllowed() else { changed = true; return }
        phase = .moving
        Task {
            if let plan {
                guard await plan.canStart(using: model, accepting: cautions), !RoomHideControl.shared.state.masksNow else {
                    changed = true
                    phase = .reviewing
                    return
                }
            }
            // One cleanup at a time: the caches are done before the folders start.
            if let caches {
                guard let moved = await caches.move() else {
                    changed = true
                    phase = .reviewing
                    return
                }
                movedCaches = moved
            }
            // Everything else dropped out of the review, so there is no folder receipt to write.
            if review.requests.isEmpty { return close(nil) }
            guard plan?.scanIsCurrent ?? true else {
                changed = true
                phase = .outcome(nil)
                return
            }
            if review.requests.contains(where: { $0.expectedStamp != nil }), !stillAllowed() {
                changed = true
                phase = .reviewing
                return
            }
            let receipt = await model.move(review.accepting(cautions), checks: plan?.checks)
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
