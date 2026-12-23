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
        var expectedIDs: Set<UUID>?
        var entryIDs: Set<UUID> { Set(candidates.map(\.id)) }
        var isCurrent: Bool { !candidates.isEmpty && (expectedIDs == nil || entryIDs == expectedIDs) }
    }

    let rows: [Row]
    let move: (Set<UUID>) async -> ActivityReceipt?
}

extension RoomCleanupReview.CacheSnapshot {
    /// Keep the original rows visible if a rescan or an exclusion makes them stale.
    @MainActor func reclaimRows(in model: RoomViewModel) -> [RoomReviewedCaches.Row] {
        let current = model.isCurrentCleanupReview(self)
        return rows.filter { selected.contains($0.id) && $0.selectedBytes > 0 }.map { row in
            let named: [RoomCleanupCandidate] = current ? row.entryIDs.compactMap { id in
                guard model.isEntrySelected(id, sourceID: row.id) else { return nil }
                return model.cleanupCandidatesByID[id]
            } : []
            return .init(id: row.id, name: row.name, url: named.count == 1 ? named.first?.url : nil,
                         bytes: row.selectedBytes, candidates: named, expectedIDs: row.entryIDs)
        }
    }
}

/// The review in front of every Disk Map move: "Move 102 GB to Trash?", previews of the chosen files, and the
/// plain line that these are the person's own folders, not caches. Trash only; History keeps a receipt.
/// Return never confirms here (Cancel is the default); the move needs a click on Move to Trash.
struct RoomFolderReviewSheet: View {
    let review: RoomFolderTrashModel.Review
    let model: RoomFolderTrashModel
    var caches: RoomReviewedCaches? = nil
    var scanIsCurrent: () -> Bool = { true }
    var goal: RoomSpacePlanGoal?
    /// Folder eligibility from the screen behind, checked again after any cache move.
    var stillAllowed: ([FolderTrashRequest]) async -> Bool = { _ in true }
    let finished: (FolderTrashReceipt?, ActivityReceipt?) -> Void

    nonisolated struct Outcome: Equatable {
        let caches: ActivityReceipt?
        let folders: FolderTrashReceipt?
        let foldersChanged: Bool
        private let movedCacheIDs: Set<UUID>

        init(caches: ActivityReceipt?, folders: FolderTrashReceipt?, foldersChanged: Bool = false) {
            self.caches = caches
            self.folders = folders
            self.foldersChanged = foldersChanged
            movedCacheIDs = Set(caches?.items.filter { $0.status == .trashed }.map(\.id) ?? [])
        }

        var movedBytes: Int64 { (folders?.movedBytes ?? 0) + (caches?.trashedBytes ?? 0) }
        var movedCount: Int { (folders?.movedCount ?? 0) + movedCacheIDs.count }

        var cacheIssue: String? {
            if caches?.finalWriteFailed == true { return "Room could not finish writing the cache receipt." }
            if caches?.items.contains(where: { $0.status == .trashed && $0.trashIdentity == nil }) == true {
                return "Use Put Back in Finder to restore the caches Room could not locate in Trash."
            }
            return nil
        }

        func isComplete(cacheIDs: Set<UUID>, folderCount: Int) -> Bool {
            cacheIDs.isSubset(of: movedCacheIDs) && (folders?.movedCount ?? 0) == folderCount
                && cacheIssue == nil && folders?.receiptWriteFailed != true
                && folders?.items.contains(where: { $0.status == .trashed && $0.trashPath == nil }) != true
        }

        func cacheStatus(_ ids: Set<UUID>) -> String? {
            let stayed = ids.subtracting(movedCacheIDs).count
            guard stayed > 0 else { return nil }
            return stayed == ids.count ? "Stayed" : "\(stayed) stayed"
        }

        func folderStayed(at index: Int) -> Bool { folders?.items[safe: index]?.status != .trashed }
    }

    private enum Phase: Equatable { case reviewing, moving, outcome(Outcome) }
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
    /// Held from the moment of the move, because the screen behind empties its list.
    @State private var submitted: [RoomReviewedCaches.Row]?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomDisk) private var disk
    @Environment(\.roomHide) private var hide
    #if DEBUG
    @Environment(\.roomReviewFixtureMeasurement) private var fixtureMeasurement
    #endif

    var body: some View {
        let selection = phase == .reviewing && !hide.masksNow && !isEmpty
            ? GainSelection(reviewID: review.id, caches: cacheRows) : nil
        let reclaim = measurement.flatMap { $0.0 == selection ? $0.1 : nil } ?? .empty
        let gain = RoomReviewGain.disk(disk, bytes: bytes, hidden: hide.masksNow, onDisk: reclaim.onDisk)
        VStack(alignment: .leading, spacing: 0) {
            RoomSheetHeading(title: title, subtitle: subtitle)
            if let gain {
                RoomReviewGain(disk: gain, reclaim: reclaim, forPlan: goal != nil).padding(.top, RoomTokens.Space.group)
            }
            if let goal, scanIsCurrent(), phase == .reviewing {
                RoomReviewTarget(goal: goal, reclaim: reclaim, measuring: !isEmpty && measurement?.0 != selection,
                                 hasSelection: !isEmpty)
            }
            if let summary = reclaim.summary {
                RoomReclaimCaption(summary).padding(.top, RoomTokens.Space.tight)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: review.origin == "copies" ? RoomTokens.Space.inner : 0) {
                    let (own, rebuilt) = parts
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
            #if ROOM_APP_STORE
            if phase == .reviewing {
                RoomStorePermissionSection(model: model, retry: { model.prepareStoreMove(review) })
                    .padding(.top, RoomTokens.Space.group)
            }
            #endif
            if changed || (phase == .reviewing && (!scanIsCurrent() || !cacheRows.allSatisfy(\.isCurrent))) {
                Text("Something changed since you ticked these. Close this and check them again.")
                    .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, RoomTokens.Space.row)
            }
            if let outcome, let message = RoomReviewPrivacy.error(outcome.cacheIssue ?? (changed ? nil : model.message),
                                                                 hidden: hide.masksNow) {
                Text(message).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, RoomTokens.Space.row)
            }
            HStack(spacing: RoomTokens.Space.row) {
                Spacer()
                if let outcome {
                    Button("Done") { close(outcome) }
                        .roomSecondary().keyboardShortcut(.defaultAction)
                } else {
                    // Keep a responder for Escape even when no row can take focus.
                    Button("Cancel") { dismiss() }
                        .roomSecondary().keyboardShortcut(.defaultAction)
                        .focusable()
                        .disabled(phase == .moving)
                    Button(phase == .moving ? "Moving to Trash" : moveTitle, action: move)
                        .roomPrimary(accent)
                        .disabled(phase != .reviewing || changed || isEmpty || hide.masksNow || !model.canMove || !scanIsCurrent()
                            || !cacheRows.allSatisfy(\.isCurrent) || !Self.canMove(cautions: cautions, accepted: accepted)
                            || !storeAllows)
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
        .interactiveDismissDisabled(phase != .reviewing)
        .onExitCommand { if phase == .reviewing { dismiss() } }
        #if ROOM_APP_STORE
        .onAppear { model.prepareStoreMove(review) }
        .onDisappear { model.discardStoreReview() }
        #endif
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
    private var parts: (own: [Int], rebuilt: [Int]) { Self.split(review.requests) }

    nonisolated static func split(_ requests: [FolderTrashRequest]) -> (own: [Int], rebuilt: [Int]) {
        let all = Array(requests.indices)
        let rebuilt = all.filter { requests[$0].project != nil || requests[$0].worktree != nil }
        return (all.filter { !rebuilt.contains($0) }, rebuilt)
    }

    /// The App Store edition moves nothing until macOS has allowed every folder in the review.
    private var storeAllows: Bool {
        #if ROOM_APP_STORE
        model.storeAllows(review)
        #else
        true
        #endif
    }

    private var cacheRows: [RoomReviewedCaches.Row] { submitted ?? caches?.rows ?? [] }
    private var isEmpty: Bool { review.requests.isEmpty && cacheRows.isEmpty }
    private var bytes: Int64 { RoomDeveloperBuildFolders.sum(review.requests.map(\.bytes) + cacheRows.map(\.bytes)) }
    private var outcome: Outcome? { if case .outcome(let result) = phase { result } else { nil } }
    private var hasParts: Bool { !parts.own.isEmpty && (!parts.rebuilt.isEmpty || !cacheRows.isEmpty) }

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
        if let outcome {
            guard outcome.movedCount > 0 else { return "Nothing moved" }
            return hide.masksNow ? "Moved to Trash" : "Moved \(RoomFormat.gb(outcome.movedBytes)) to Trash"
        }
        if isEmpty { return "Nothing to move" }
        return RoomReviewWords.title(bytes, hidden: hide.masksNow)
    }

    private var subtitle: String {
        if let outcome {
            let stayed = review.requests.count - (outcome.folders?.movedCount ?? 0)
                + cacheRows.reduce(into: Set<UUID>()) { $0.formUnion($1.entryIDs) }.count - (outcome.caches?.trashedCount ?? 0)
            if stayed == 1 { return "1 item stayed where it was." }
            if stayed > 1 { return "\(stayed) items stayed where they were." }
            return "See the receipt details below."
        }
        if review.origin == "copies" { return "Only selected copies move. Room checks the kept file again." }
        if review.isCleanUp || !cacheRows.isEmpty {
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
                if let status = outcome?.cacheStatus(row.entryIDs) {
                    Text(status).foregroundStyle(RoomTokens.Ink.secondary)
                }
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

    private func copyLabel(_ action: String, _ url: URL) -> some View {
        let label = review.copyLabels[url] ?? url.path
        return RoomMaskable(action + " · " + label, kind: .name, spoken: action + ", " + url.path)
            .lineLimit(1).truncationMode(.middle)
            .help(hide.masksNow ? "Path hidden" : url.path)
    }

    private func row(index: Int, request: FolderTrashRequest, parent: URL?, note: String?) -> some View {
        let item = outcome?.folders?.items[safe: index]
        let isFolder = request.project != nil || request.url.hasDirectoryPath
        let url = phase == .reviewing && !isFolder ? request.url : nil
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: RoomTokens.Space.row) {
                RoomThumbnail(url: url, size: RoomTokens.Screen2.iconSmall, fallback: isFolder ? .folder : .doc)
                VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                    if let keeper = request.copyKeeper {
                        copyLabel("Move", request.url)
                        copyLabel("Keep", keeper.url)
                            .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    } else {
                        regularLabel(index, parent: parent)
                    }
                }
                Spacer(minLength: RoomTokens.Space.row)
                if outcome?.folderStayed(at: index) == true {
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

    @ViewBuilder private func regularLabel(_ index: Int, parent: URL?) -> some View {
        RoomMaskable(review.names[index], kind: .name).lineLimit(1).truncationMode(.middle)
        if let parent { RoomReviewParent(parent: parent) }
    }

    /// One submit only: the button disables and the sheet stays put until the move has finished.
    private func move() {
        guard phase == .reviewing, !changed, !hide.masksNow, model.canMove, scanIsCurrent(), !isEmpty, storeAllows,
              let cautions, Self.canMove(cautions: cautions, accepted: accepted) else { return }
        let rows = cacheRows
        submitted = rows
        phase = .moving
        Task {
            guard let result = await moveReviewedItems(cautions: cautions) else {
                changed = true
                submitted = nil
                phase = .reviewing
                return
            }
            changed = result.foldersChanged
            if result.isComplete(cacheIDs: Set(rows.flatMap(\.entryIDs)), folderCount: review.requests.count) {
                close(result)
            } else {
                phase = .outcome(result)
            }
        }
    }

    func moveReviewedItems(cautions: [Set<FolderCaution>]) async -> Outcome? {
        let rows = caches?.rows ?? []
        guard cautions.count == review.requests.count, !(review.requests.isEmpty && rows.isEmpty),
              rows.allSatisfy(\.isCurrent), await stillAllowed(review.requests),
              !Task.isCancelled, scanIsCurrent(), !RoomHideControl.shared.state.masksNow else { return nil }
        // One cleanup at a time: the caches are done before the folders start.
        let cacheReceipt = rows.isEmpty ? nil : await caches?.move(Set(rows.flatMap(\.entryIDs)))
        guard rows.isEmpty || cacheReceipt != nil else { return nil }
        guard !review.requests.isEmpty else { return Outcome(caches: cacheReceipt, folders: nil) }
        let stillTickable = if cacheReceipt != nil || review.requests.contains(where: { $0.expectedStamp != nil }) {
            await stillAllowed(review.requests)
        } else {
            true
        }
        guard stillTickable, scanIsCurrent(), !RoomHideControl.shared.state.masksNow else {
            return cacheReceipt.map { Outcome(caches: $0, folders: nil, foldersChanged: true) }
        }
        return Outcome(caches: cacheReceipt, folders: await model.move(review.accepting(cautions)))
    }

    private func close(_ result: Outcome) {
        finished(result.folders, result.caches)
        dismiss()
    }
}

private extension Array {
    nonisolated subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
