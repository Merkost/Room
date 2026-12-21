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
    var planGoal: RoomSpacePlanGoal?
    var adjustPlan: (() -> Void)?
    var selectionChanged: ((RoomReviewReclaim.RowID, Set<RoomReviewReclaim.RowID>) -> Void)?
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
        let excluded: Set<RoomReviewReclaim.RowID>
    }

    @State private var phase = Phase.reviewing
    /// Nil while Room is still looking inside what was ticked.
    @State private var cautions: [Set<FolderCaution>]?
    @State private var measurement: (GainSelection, RoomReviewReclaim)?
    @State private var snapshots = RoomLocalSnapshots()
    @State private var accepted = false
    @State private var changed = false
    @State private var excluded: Set<RoomReviewReclaim.RowID> = []
    @State private var submitted: RoomReviewItems?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomDisk) private var disk
    @Environment(\.roomHide) private var hide
    #if DEBUG
    @Environment(\.roomReviewFixtureMeasurement) private var fixtureMeasurement
    #endif

    var body: some View {
        let chosen = submitted ?? RoomReviewItems(review, caches: cacheRows, omitting: excluded)
        let warnings = chosen.cautions(from: cautions)
        let selection = phase == .reviewing && !hide.masksNow && !chosen.isEmpty
            ? GainSelection(reviewID: review.id, caches: cacheRows, excluded: excluded) : nil
        let reclaim = measurement.flatMap { $0.0 == selection ? $0.1 : nil } ?? .empty
        let gain = RoomReviewGain.disk(disk, bytes: chosen.bytes, hidden: hide.masksNow, onDisk: reclaim.onDisk)
        VStack(alignment: .leading, spacing: 0) {
            RoomSheetHeading(title: title(chosen), subtitle: subtitle)
            if let gain {
                RoomReviewGain(disk: gain, reclaim: reclaim, forPlan: planGoal != nil).padding(.top, RoomTokens.Space.group)
            }
            if let planGoal, scanIsCurrent(), phase == .reviewing {
                RoomReviewTarget(goal: planGoal, reclaim: reclaim, measuring: !chosen.isEmpty && measurement?.0 != selection,
                                 hasSelection: !chosen.isEmpty,
                                 adjust: adjustPlan.map { action in { dismiss(); action() } })
            }
            if let summary = reclaim.summary {
                RoomReclaimCaption(summary).padding(.top, RoomTokens.Space.tight)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: review.origin == "copies" ? RoomTokens.Space.inner : 0) {
                    let (own, rebuilt) = parts
                    let parents = repeatedNameParents(including: cacheRows)
                    if hasParts { part("May be your only copy") }
                    ForEach(own, id: \.self) { folderRow($0, parent: parents[$0], note: reclaim.rowNotes[.folder($0)]) }
                    if hasParts { part("Your apps and tools make these again").padding(.top, RoomTokens.Space.row) }
                    ForEach(rebuilt, id: \.self) { folderRow($0, parent: parents[$0], note: reclaim.rowNotes[.folder($0)]) }
                    ForEach(Array(cacheRows.enumerated()), id: \.element.id) { index, row in
                        let parent = parents[visible.names.count + index]
                        HStack(spacing: RoomTokens.Space.row) {
                            check(.cache(row.id), name: row.name, parent: parent)
                            cacheRow(row, parent: parent, note: reclaim.rowNotes[.cache(row.id)])
                        }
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
                } else if warnings?.contains(where: { !$0.isEmpty }) == true {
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
            if changed || (phase == .reviewing && (!scanIsCurrent() || !chosen.caches.allSatisfy(\.isCurrent))) {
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
                    Button(phase == .moving ? "Moving to Trash" : moveTitle(chosen), action: move)
                        .roomPrimary(accent)
                        .disabled(phase != .reviewing || changed || chosen.isEmpty || hide.masksNow || !model.canMove || !scanIsCurrent()
                            || !chosen.caches.allSatisfy(\.isCurrent) || !Self.canMove(cautions: warnings, accepted: accepted)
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
                                                            scopes: scopes, snapshots: count, omitting: selection.excluded)
            if !Task.isCancelled { measurement = (selection, result) }
        }
    }

    /// The person's own things, then what comes back by itself.
    private var parts: (own: [Int], rebuilt: [Int]) {
        let requests = visible.requests
        let all = Array(requests.indices)
        return (all.filter { requests[$0].project == nil }, all.filter { requests[$0].project != nil })
    }

    /// The App Store edition moves nothing until macOS has allowed every folder in the review.
    private var storeAllows: Bool {
        #if ROOM_APP_STORE
        model.storeAllows(review)
        #else
        true
        #endif
    }

    private var visible: RoomFolderTrashModel.Review { submitted?.folders ?? review }
    private var cacheRows: [RoomReviewedCaches.Row] { submitted?.caches ?? caches?.rows ?? [] }
    private var outcome: Outcome? { if case .outcome(let result) = phase { result } else { nil } }
    private var hasParts: Bool { !parts.own.isEmpty && (!parts.rebuilt.isEmpty || !cacheRows.isEmpty) }

    private func repeatedNameParents(including cacheRows: [RoomReviewedCaches.Row]) -> [URL?] {
        guard !cacheRows.isEmpty else { return visible.repeatedNameParents }
        let folderNames: [(String, URL?)] = zip(visible.names, visible.requests).map { ($0, $1.url.deletingLastPathComponent()) }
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

    private func title(_ chosen: RoomReviewItems) -> String {
        if let outcome {
            guard outcome.movedCount > 0 else { return "Nothing moved" }
            return hide.masksNow ? "Moved to Trash" : "Moved \(RoomFormat.gb(outcome.movedBytes)) to Trash"
        }
        if chosen.isEmpty { return "Nothing to move" }
        return RoomReviewWords.title(chosen.bytes, hidden: hide.masksNow)
    }

    private var subtitle: String {
        if let outcome {
            let stayed = visible.requests.count - (outcome.folders?.movedCount ?? 0)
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

    private func moveTitle(_ chosen: RoomReviewItems) -> String {
        chosen.isEmpty || hide.masksNow ? "Move to Trash" : "Move \(RoomFormat.gb(chosen.bytes)) to Trash"
    }

    @ViewBuilder private func check(_ id: RoomReviewReclaim.RowID, name: String, parent: URL?) -> some View {
        if planGoal != nil, phase == .reviewing {
            Toggle(RoomReviewNames.spoken(name, parent: parent, hidden: hide.masksNow), isOn: Binding(get: {
                !excluded.contains(id)
            }, set: { selected in
                guard !hide.masksNow, phase == .reviewing, scanIsCurrent() else { return }
                if selected { excluded.remove(id) } else { excluded.insert(id) }
                if case .folder = id { accepted = false }
                selectionChanged?(id, excluded)
            }))
            .toggleStyle(.checkbox).labelsHidden()
            .disabled(hide.masksNow || changed || !scanIsCurrent())
            .accessibilityIdentifier("RoomPlanReviewRow")
        }
    }

    private func folderRow(_ index: Int, parent: URL?, note: String?) -> some View {
        HStack(spacing: RoomTokens.Space.row) {
            check(.folder(index), name: visible.names[index], parent: parent)
            row(index: index, request: visible.requests[index], parent: parent, note: note)
        }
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

    #if !ROOM_APP_STORE
    private func copyLabel(_ action: String, _ url: URL) -> some View {
        let label = visible.copyLabels[url] ?? url.path
        return RoomMaskable(action + " · " + label, kind: .name, spoken: action + ", " + url.path)
            .lineLimit(1).truncationMode(.middle)
            .help(hide.masksNow ? "Path hidden" : url.path)
    }
    #endif

    private func row(index: Int, request: FolderTrashRequest, parent: URL?, note: String?) -> some View {
        let item = outcome?.folders?.items[safe: index]
        let isFolder = request.project != nil || request.url.hasDirectoryPath
        let url = phase == .reviewing && !isFolder ? request.url : nil
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: RoomTokens.Space.row) {
                RoomThumbnail(url: url, size: RoomTokens.Screen2.iconSmall, fallback: isFolder ? .folder : .doc)
                VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                    #if !ROOM_APP_STORE
                    if let keeper = request.copyKeeper {
                        copyLabel("Move", request.url)
                        copyLabel("Keep", keeper.url)
                            .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    } else {
                        regularLabel(index, parent: parent)
                    }
                    #else
                    regularLabel(index, parent: parent)
                    #endif
                }
                Spacer(minLength: RoomTokens.Space.row)
                if outcome?.folderStayed(at: index) == true {
                    Text("Stayed").foregroundStyle(RoomTokens.Ink.secondary)
                }
                RoomMaskable(RoomFormat.gb(request.bytes)).foregroundStyle(RoomTokens.Ink.secondary)
            }
            if phase == .reviewing, !excluded.contains(.folder(index)), let found = cautions, found.indices.contains(index) {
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
        RoomMaskable(visible.names[index], kind: .name).lineLimit(1).truncationMode(.middle)
        if let parent { RoomReviewParent(parent: parent) }
    }

    /// One submit only: the button disables and the sheet stays put until the move has finished.
    private func move() {
        let omitted = excluded
        let chosen = RoomReviewItems(review, caches: cacheRows, omitting: omitted)
        guard phase == .reviewing, !changed, !hide.masksNow, model.canMove, scanIsCurrent(), !chosen.isEmpty, storeAllows,
              let cautions, Self.canMove(cautions: chosen.cautions(from: cautions), accepted: accepted) else { return }
        submitted = chosen
        phase = .moving
        Task {
            guard let result = await moveReviewedItems(cautions: cautions, omitting: omitted) else {
                changed = true
                submitted = nil
                phase = .reviewing
                return
            }
            changed = result.foldersChanged
            if result.isComplete(cacheIDs: chosen.cacheIDs, folderCount: chosen.folders.requests.count) {
                close(result)
            } else {
                phase = .outcome(result)
            }
        }
    }

    func moveReviewedItems(cautions all: [Set<FolderCaution>],
                           omitting excluded: Set<RoomReviewReclaim.RowID> = []) async -> Outcome? {
        guard excluded.isEmpty || planGoal != nil else { return nil }
        let chosen = RoomReviewItems(review, caches: caches?.rows ?? [], omitting: excluded)
        guard let cautions = chosen.cautions(from: all) else { return nil }
        let folders = chosen.folders
        guard !chosen.isEmpty, chosen.caches.allSatisfy(\.isCurrent), await stillAllowed(folders.requests),
              !Task.isCancelled, scanIsCurrent(), !RoomHideControl.shared.state.masksNow else { return nil }
        // One cleanup at a time: the caches are done before the folders start.
        let cacheReceipt = chosen.caches.isEmpty ? nil : await caches?.move(chosen.cacheIDs)
        guard chosen.caches.isEmpty || cacheReceipt != nil else { return nil }
        guard !folders.requests.isEmpty else { return Outcome(caches: cacheReceipt, folders: nil) }
        let stillTickable = if cacheReceipt != nil || folders.requests.contains(where: { $0.expectedStamp != nil }) {
            await stillAllowed(folders.requests)
        } else {
            true
        }
        guard stillTickable, scanIsCurrent(), !RoomHideControl.shared.state.masksNow else {
            return cacheReceipt.map { Outcome(caches: $0, folders: nil, foldersChanged: true) }
        }
        return Outcome(caches: cacheReceipt, folders: await model.move(folders.accepting(cautions)))
    }

    private func close(_ result: Outcome) {
        finished(result.folders, result.caches)
        dismiss()
    }
}

private extension Array {
    nonisolated subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
