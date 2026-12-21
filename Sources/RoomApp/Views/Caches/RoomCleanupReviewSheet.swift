import RoomCore
import SwiftUI

struct RoomCleanupReviewSheet: View {
    @Environment(\.roomHide) private var hide
    private var hidden: Bool { hide.masksNow }
    let model: RoomViewModel
    var cacheSnapshot: RoomCleanupReview.CacheSnapshot? = nil
    var mapCleanup: RoomMapCleanup? = nil
    var spacePlan: RoomSpacePlanCacheReview? = nil
    var spacePlanScanIsCurrent: () -> Bool = { true }
    var adjustPlan: (() -> Void)?
    var planMoved: ((UUID) -> Void)?
    var canAccessMapCleanup: () -> Bool = { true }
    /// Set when the review is drawn in the window (`roomSheetOverlay`) rather than as a system sheet.
    var close: (() -> Void)? = nil
    @Environment(\.dismiss) private var systemDismiss
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomDisk) private var disk
    @Environment(\.roomMotion) private var motion
    #if DEBUG
    @Environment(\.roomReviewFixtureMeasurement) private var fixtureMeasurement
    #endif
    @State private var committed: RoomCleanupReview?
    /// Held from the moment of the move, so the sheet's words do not change as the list empties.
    @State private var committedComesBack = false
    @State private var reviewSelection: Set<String>?
    @State private var listHeight: CGFloat?
    @State private var measurement: (Set<UUID>, RoomReviewReclaim)?
    @State private var snapshots = RoomLocalSnapshots()

    private var cacheScanIsCurrent: Bool {
        guard let cacheSnapshot else { return false }
        return model.isCurrentCleanupReview(cacheSnapshot)
    }

    private var reviewRows: [RoomCleanupReview.Row] {
        spacePlan?.rows ?? mapCleanup?.rows ?? cacheSnapshot?.rows ?? []
    }
    private var selectedRows: Set<String> {
        if mapCleanup != nil || spacePlan != nil {
            return reviewSelection ?? Set(reviewRows.map(\.id)).subtracting(mapCleanup?.unticked ?? [])
        }
        return reviewSelection ?? cacheSnapshot?.selected ?? []
    }

    private var presentation: RoomCleanupReview {
        if let committed { return committed }
        #if ROOM_APP_STORE
        return .init(rows: reviewRows, selected: selectedRows, store: true,
            allowed: model.storeGrantedPaths, phase: model.isPreparingStoreReview ? .preparingAccess : .reviewing)
        #else
        return .init(rows: reviewRows, selected: selectedRows, store: false)
        #endif
    }

    private func comesBack(_ review: RoomCleanupReview) -> Bool {
        committed == nil ? spacePlan != nil || RoomReviewWords.comesBack(model.reviewLosses(review)) : committedComesBack
    }

    private func dismiss() {
        if let close { close() } else { systemDismiss() }
    }

    var body: some View {
        let review = presentation
        let issue = selectionIssue(review)
        let parents = RoomReviewNames.parents(for: review.rows.map { ($0.name, $0.reviewParent) })
        let saved = review.phase == .moving
            ? Set(model.cleanupProgress.filter { $0.value == .trashed }.keys)
            : []
        let ticked = review.tickedRows(reported: saved)
        let kind: RoomReviewWords.Kind = mapCleanup == nil ? .caches : .cachesInFolder
        let selection = !hidden && committed == nil && issue == nil ? review.selectedEntryIDs : []
        let reclaim = measurement.flatMap { $0.0 == selection ? $0.1 : nil } ?? .empty
        let gain = RoomReviewGain.disk(disk, bytes: review.selectedBytes, hidden: hidden, onDisk: reclaim.onDisk)
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: RoomReviewWords.title(review.selectedBytes, hidden: hidden))
                .font(RoomTokens.Screen2.sheetTitle)
                .tracking(-0.5)
                .monospacedDigit()
                .foregroundStyle(RoomTokens.Ink.graphite)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(hidden ? "Move selected items to Trash?" : RoomReviewWords.title(review.selectedBytes, hidden: false))
            Text(RoomReviewWords.body(kind, comesBack: comesBack(review), verifiedNPM: review.onlyVerifiedNPM))
                .font(RoomTokens.Typography.body)
                .foregroundStyle(RoomTokens.Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, RoomTokens.Space.tight)
            if let gain {
                RoomReviewGain(disk: gain, reclaim: reclaim, forPlan: spacePlan?.goal != nil).padding(.top, RoomTokens.Space.group)
            }
            if let goal = spacePlan?.goal, issue == nil, committed == nil {
                RoomReviewTarget(goal: goal, reclaim: reclaim,
                                 measuring: !selection.isEmpty && measurement?.0 != selection,
                                 hasSelection: !selection.isEmpty,
                                 adjust: review.canCancel && !model.isWorking ? adjustPlan : nil)
            }
            if let summary = reclaim.summary {
                RoomReclaimCaption(summary).padding(.top, RoomTokens.Space.tight)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    #if ROOM_APP_STORE
                    if review.selectedBytes > 0 && issue == nil {
                        RoomStorePermissionSection(model: model, retry: { Task { await prepareStoreReview() } },
                            canApprove: { selectionIssue(presentation) == nil })
                            .padding(.bottom, RoomTokens.Space.row)
                    }
                    #endif
                    ForEach(Array(review.rows.enumerated()), id: \.element.id) { index, row in
                        let keptNote = mapCleanup?.unticked.contains(row.id) == true && !review.selected.contains(row.id)
                            ? "Unticked because you chose Keep" : nil
                        reviewRow(row, review: review, parent: parents[index], ticked: ticked.contains(row.id), editable: review.canCancel
                                  && model.canEditSelection && issue == nil, note: reclaim.rowNotes[.cache(row.id)] ?? keptNote)
                    }
                    // These sentences name the apps and tools behind the rows, which Hide keeps back.
                    let consequences = hidden ? [] : review.beforeYouMove(keptBytes: nil, keptExample: nil, format: format)
                    if review.onlyVerifiedNPM {
                        DisclosureGroup("Details") {
                            if consequences.isEmpty {
                                Text("Room checks the SHA-512 digest and a minimum age of 30 days. Installed packages and indexes stay in place.")
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                reviewNotes(consequences)
                            }
                        }
                        .font(RoomTokens.Typography.caption)
                        .foregroundStyle(RoomTokens.Ink.secondary)
                        .padding(.top, RoomTokens.Space.row)
                    } else {
                        if !consequences.isEmpty { reviewNotes(consequences).padding(.top, RoomTokens.Space.row) }
                    }
                    if let issue {
                        Text(issue)
                            .foregroundStyle(RoomTokens.Ink.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, RoomTokens.Space.row)
                            .accessibilityIdentifier("RoomMapCleanupUnavailable")
                    }
                    if let message = RoomReviewPrivacy.error(model.errorMessage, hidden: hidden) {
                        Text(message)
                            .foregroundStyle(RoomTokens.Ink.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, RoomTokens.Space.row)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { listHeight = $0 })
            }
            // As tall as the list, up to 300 pt, so a short review has no empty band above the buttons.
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(300, listHeight ?? CGFloat(review.rows.count) * RoomTokens.Screen2.sheetRow))
            .padding(.top, RoomTokens.Space.group)
            HStack(spacing: RoomTokens.Space.row) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .roomQuiet().keyboardShortcut(.cancelAction)
                    .disabled(!review.canCancel || model.isWorking)
                Button {
                    move(review)
                } label: {
                    RoomChangingLabel(value: review.phase == .moving, animates: !hidden, alignment: .center) {
                        Text(commitLabel(review.commit))
                    }
                }
                .roomPrimary(accent).keyboardShortcut(spacePlan == nil ? .defaultAction : nil)
                .disabled(issue != nil || !canCommit(review))
                .help(issue ?? "")
                .accessibilityLabel(commitLabel(review.commit))
                .accessibilityIdentifier("RoomReviewMoveButton")
            }
            .padding(.top, RoomTokens.Space.group)
        }
        .font(RoomTokens.Typography.body)
        .padding(.horizontal, RoomTokens.Screen2.sheetPad)
        .padding(.top, RoomTokens.Screen2.sheetPad)
        .padding(.bottom, RoomTokens.Screen2.sheetPadBottom)
        .frame(width: RoomTokens.Screen2.sheetWidth)
        .interactiveDismissDisabled(!review.canCancel || model.isWorking)
        .onExitCommand { if review.canCancel && !model.isWorking { dismiss() } }
        .task(id: selection, priority: .utility) {
            guard !Task.isCancelled else { return }
            measurement = nil
            guard !selection.isEmpty else { return }
            #if DEBUG
            if let fixtureMeasurement {
                measurement = (selection, fixtureMeasurement)
                return
            }
            #endif
            let candidates = model.cleanupCandidatesByID
            let scopes = model.reclaimScopes
            let count = await snapshots.value()
            guard !Task.isCancelled else { return }
            let result = await RoomReclaimCache.shared.review(cacheRows: review.selectedRows, candidatesByID: candidates,
                                                            scopes: scopes, snapshots: count)
            if !Task.isCancelled { measurement = (selection, result) }
        }
        #if ROOM_APP_STORE
        .task(id: hidden) { await prepareStoreReview() }
        .onChange(of: issue) { _, issue in
            if issue != nil && committed == nil { model.discardStoreReview() }
        }
        .onDisappear { model.discardStoreReview() }
        #endif
    }

    private func reviewNotes(_ consequences: [String]) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
            ForEach(consequences, id: \.self) { line in
                Text(line).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// One chosen place: tick (editable while reviewing), its real icon, name, size; a check once saved in the receipt.
    private func reviewRow(_ row: RoomCleanupReview.Row, review: RoomCleanupReview, parent: URL?, ticked: Bool, editable: Bool,
                           note: String?) -> some View {
        let selected = review.selected.contains(row.id)
        let partial = selected && row.selectedBytes < row.bytes
        let path = row.location ?? model.sources.first { $0.id == row.id }?.path
        let kept = !ticked && review.phase == .moving && row.entryIDs.contains { model.cleanupProgress[$0] == .failed }
        let size = RoomFormat.gb(row.selectedBytes)
        return Button {
            setSelection(row.id, selected: !selectedRows.contains(row.id))
        } label: {
            HStack(spacing: RoomTokens.Space.row) {
                RoomTick(on: selected, partial: partial)
                RoomThingIcon(path: path, name: row.name, fallback: .box, size: RoomTokens.Screen2.iconSmall)
                VStack(alignment: .leading, spacing: 1) {
                    RoomMaskable(row.name, kind: .name).foregroundStyle(selected ? RoomTokens.Ink.graphite : RoomTokens.Ink.tertiary)
                        .lineLimit(1)
                    if let parent {
                        RoomReviewParent(parent: parent)
                    } else {
                        rowDetail(row).font(RoomTokens.Typography.caption).lineLimit(1)
                    }
                    if let note { RoomReclaimCaption(note) }
                }
                Spacer(minLength: RoomTokens.Space.row)
                if ticked {
                    RoomCheckmarkPath()
                        .stroke(accent.text, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .frame(width: 9, height: 6)
                        .accessibilityLabel("Saved in receipt")
                } else if kept {
                    Text("Kept").foregroundStyle(RoomTokens.Ink.secondary)
                }
                RoomMaskable(size)
                    .foregroundStyle(RoomTokens.Ink.secondary)
            }
            .frame(minHeight: RoomTokens.Screen2.sheetRow)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!editable)
        .help(hidden ? "" : row.location ?? "")
        .accessibilityLabel(RoomReviewNames.spoken(row.name, parent: parent, hidden: hidden))
        // The button speaks as one element, so the size and how the move went are said here.
        .accessibilityValue([
            RoomReviewWords.rowValue(size: size, selected: selected, partial: partial, saved: ticked, kept: kept, hidden: hidden),
            hidden ? nil : note
        ].compactMap { $0 }.joined(separator: ", "))
    }

    private func selectionIssue(_ review: RoomCleanupReview) -> String? {
        guard review.phase != .moving else { return nil }
        if let cacheSnapshot {
            return model.cleanupReviewIssue(in: cacheSnapshot, review: review, hidden: hidden)
        }
        if let spacePlan {
            if hidden { return "Show names to review these items before moving them." }
            if !spacePlanScanIsCurrent() || !model.isCurrentSpacePlanReview(spacePlan, entryIDs: review.selectedEntryIDs) {
                return "The scan changed. Close this review and make a new plan."
            }
        }
        guard let mapCleanup else { return nil }
        if hidden { return "Reveal item names to review this Disk Map selection." }
        if !canAccessMapCleanup() { return "Disk Map changed. Close this review and select the item again." }
        if !model.isCurrentMapSelection(mapCleanup, entryIDs: review.selectedEntryIDs) {
            return "The scan changed. Close this review and scan again."
        }
        return nil
    }

    @ViewBuilder private func rowDetail(_ row: RoomCleanupReview.Row) -> some View {
        if let location = row.location, let mapCleanup {
            let components = URL(fileURLWithPath: location).pathComponents
            let parents = components.dropFirst(mapCleanup.location.pathComponents.count).dropLast()
            if !parents.isEmpty {
                Text(hidden ? "Location hidden" : parents.joined(separator: "/"))
                    .foregroundStyle(RoomTokens.Ink.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
        // Cache rows stay one line (mockup `.sheet li`); what moving means is said once under the list.
    }

    private func setSelection(_ id: String, selected: Bool) {
        if let cacheSnapshot, !model.setReviewSelection(in: cacheSnapshot, id: id, selected: selected) { return }
        var updated = selectedRows
        if selected { updated.insert(id) } else { updated.remove(id) }
        reviewSelection = updated
        if cacheSnapshot != nil { return }
        if let spacePlan, let row = reviewRows.first(where: { $0.id == id }) {
            model.setSpacePlanReviewSelection(spacePlan, row: row, selected: selected)
        }
        #if ROOM_APP_STORE
        let ids = Set(reviewRows.filter { updated.contains($0.id) }.flatMap(\.entryIDs))
        if let mapCleanup {
            if model.hasStoreCleanupReview {
                model.updateStoreMapCleanupReview(mapCleanup, entryIDs: ids)
            } else {
                Task { await prepareStoreReview() }
            }
        }
        if let spacePlan { model.updateStoreSpacePlanReview(spacePlan, entryIDs: ids) }
        #endif
    }

    #if ROOM_APP_STORE
    private func prepareStoreReview() async {
        guard !Task.isCancelled, committed == nil, selectionIssue(presentation) == nil else { return }
        if let spacePlan {
            let ids = presentation.selectedEntryIDs
            await model.prepareStoreCleanupReview(for: ids) {
                !hidden && !RoomHideControl.shared.state.masksNow && spacePlanScanIsCurrent()
                    && model.isCurrentSpacePlanReview(spacePlan, entryIDs: ids)
            }
        } else if let mapCleanup {
            await model.prepareStoreMapCleanupReview(mapCleanup, entryIDs: presentation.selectedEntryIDs) {
                !hidden && canAccessMapCleanup()
            }
        } else {
            guard cacheScanIsCurrent else { return }
            let ids = presentation.selectedEntryIDs
            await model.prepareStoreCleanupReview(for: ids) {
                cacheScanIsCurrent && !RoomHideControl.shared.state.masksNow && model.selectedEntryIDs == ids
            }
        }
    }
    #endif

    private func move(_ review: RoomCleanupReview) {
        guard committed == nil, selectionIssue(review) == nil, canCommit(review) else { return }
        var moving = review
        moving.phase = .moving
        committedComesBack = comesBack(review)
        committed = moving
        Task {
            if let mapCleanup {
                guard !hidden, canAccessMapCleanup(),
                      model.canCleanMapSelection(mapCleanup, entryIDs: review.selectedEntryIDs) else {
                    committed = nil
                    return
                }
                await model.cleanMapSelection(mapCleanup, entryIDs: review.selectedEntryIDs)
            } else {
                guard let moved = await moveCaches(review) else {
                    committed = nil
                    return
                }
                if moved.trashedCount > 0 { planMoved?(moved.id) }
            }
            committed = nil
            #if ROOM_APP_STORE
            if model.lastStoreMoveCompleted { dismiss() }
            #else
            if model.movedReceipt != nil || model.errorMessage == nil { dismiss() }
            #endif
        }
    }

    func moveCaches(_ review: RoomCleanupReview) async -> ActivityReceipt? {
        if let spacePlan, !(await spacePlan.scan.isOnCurrentDisk()) {
            model.errorMessage = "Disk changed. Close this review and scan again."
            return nil
        }
        let ids = review.selectedEntryIDs
        return await model.cleanSelected(reviewedIDs: ids) {
            guard !RoomHideControl.shared.state.masksNow else { return false }
            guard let spacePlan else { return cacheScanIsCurrent }
            return !hidden && spacePlanScanIsCurrent()
                && model.isCurrentSpacePlanReview(spacePlan, entryIDs: ids)
        }
    }

    private func canCommit(_ review: RoomCleanupReview) -> Bool {
        guard review.canCommit else { return false }
        if let mapCleanup {
            guard !hidden, canAccessMapCleanup(),
                  model.canCleanMapSelection(mapCleanup, entryIDs: review.selectedEntryIDs) else { return false }
            #if ROOM_APP_STORE
            return model.hasStoreCleanupApproval(for: review.selectedEntryIDs)
            #else
            return true
            #endif
        }
        if let spacePlan {
            guard !hidden, model.canEditSelection, spacePlanScanIsCurrent(),
                  model.isCurrentSpacePlanReview(spacePlan, entryIDs: review.selectedEntryIDs) else { return false }
            #if ROOM_APP_STORE
            return model.hasStoreCleanupApproval(for: review.selectedEntryIDs)
            #else
            return true
            #endif
        }
        guard cacheScanIsCurrent, model.canReviewCleanup else { return false }
        #if ROOM_APP_STORE
        return model.hasStoreCleanupApproval(for: review.selectedEntryIDs)
        #else
        return true
        #endif
    }

    private func commitLabel(_ commit: RoomCleanupReview.Commit) -> String {
        switch commit {
        case .move(let bytes): hidden ? "Move to Trash" : "Move \(format(bytes)) to Trash"
        case .selectAtLeastOne: "Select at least one item"
        case .allow(let count): hidden ? "Allow folders to continue"
            : "Allow \(count) \(count == 1 ? "folder" : "folders") to continue"
        case .checkingAccess: "Checking folders…"
        case .moving: "Moving to Trash"
        }
    }

    private func format(_ bytes: Int64) -> String {
        if mapCleanup != nil { return RoomCachesVisibility.figure(RoomFormat.gb(bytes), hidden: hidden) }
        return RoomCachesVisibility.bytes(bytes, hidden: hidden)
    }
}

struct RoomReviewParent: View {
    let parent: URL
    @Environment(\.roomHide) private var hide

    var body: some View {
        let path = (parent.path as NSString).abbreviatingWithTildeInPath
        RoomMaskable(path, kind: .name, spoken: parent.path)
            .font(RoomTokens.Typography.caption)
            .foregroundStyle(RoomTokens.Ink.secondary)
            .lineLimit(1).truncationMode(.middle)
            .help(hide.masksNow ? "" : path)
    }
}

extension RoomViewModel {
    /// What each selected review row would lose, from the rules that matched it. A Disk Map row is a single item, so it
    /// takes the loss of the place that holds it.
    func reviewLosses(_ review: RoomCleanupReview) -> [RoomLoss] {
        var losses: [RoomLoss] = []
        var items: Set<UUID> = []
        for row in review.selectedRows {
            if RoomCacheRow.isRecentKey(row.id), let found = recentRows.first(where: { $0.id == row.id }) {
                losses.append(lossLabel(of: found.sourceID, \.isRecent).loss)
            } else if RoomCacheRow.isOfferedKey(row.id), let found = offeredRows.first(where: { $0.id == row.id }) {
                losses.append(lossLabel(of: found.sourceID, \.isOffered).loss)
            } else if sources.contains(where: { $0.id == row.id }) {
                losses.append(lossLabel(of: row.id, \.isEligible).loss)
            } else {
                items.formUnion(row.entryIDs)
                if row.entryIDs.isEmpty { losses.append(.unknown) }
            }
        }
        for source in sources where !items.isEmpty {
            let held = items.intersection(cleanupCandidates(for: source.id).map(\.id))
            guard !held.isEmpty else { continue }
            items.subtract(held)
            losses.append(lossLabel(of: source.id, \.isEligible).loss)
        }
        if !items.isEmpty { losses.append(.unknown) }
        return losses
    }
}
