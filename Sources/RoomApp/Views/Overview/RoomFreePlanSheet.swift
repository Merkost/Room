import RoomCore
import SwiftUI

nonisolated enum RoomFreePlanWords {
    static func progress(_ plan: FreePlan, format: (Int64) -> String) -> String {
        plan.shortfall == 0 ? "\(format(plan.tickedBytes)) ticked, enough for your goal"
            : "\(format(plan.tickedBytes)) ticked, \(format(plan.shortfall)) to go"
    }

    /// Said when ticking everything listed would still fall short, so the goal is not left looking reachable.
    static func reach(_ plan: FreePlan, format: (Int64) -> String) -> String? {
        guard plan.everythingBytes < plan.target else { return nil }
        return "Everything listed here comes to \(format(plan.everythingBytes)). Developer and Disk Map may hold more."
    }

    static let trashNote = "Moving to Trash frees nothing until you empty the Trash."
}

/// "Free 20 GB": what could go toward a goal in one list, cheapest to lose first. It moves nothing itself. Ticks are
/// the same ticks as on Caches, and both reviews are the ones Caches uses.
struct RoomFreePlanSheet: View {
    let model: RoomViewModel
    var folderTrash: RoomFolderTrashModel? = nil
    let freeBytes: Int64
    let goalBytes: Int64?
    let reviewCaches: () -> Void
    let openDeveloper: () -> Void
    var folderMoved: (FolderTrashReceipt) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomHide) private var hide
    @Environment(\.roomAccent) private var accent
    @State private var gigabytes = 0
    @State private var review: RoomFolderTrashModel.Review?

    private static let found = "found:"

    private var target: Int64 {
        gigabytes > 0 ? Int64(gigabytes) * 1_000_000_000
            : FreePlan.suggestedTarget(free: freeBytes, goal: goalBytes)
    }

    private func items(_ groups: [RoomFoundGroup]) -> [FreePlanItem] {
        var items = model.sources.filter(\.isAvailable).map { source in
            let ticked = model.selection.contains(source.id)
            return FreePlanItem(id: source.id, name: source.name,
                                bytes: ticked ? model.selectedBytes(for: source.id) : source.eligibleBytes,
                                label: model.lossLabel(of: source.id, \.isEligible), ready: true, ticked: ticked)
        }
        for (rows, matches) in [(model.recentRows, \Eligibility.isRecent), (model.offeredRows, \Eligibility.isOffered)] {
            items += rows.map { row in
                let ticked = model.selection.contains(row.id)
                return FreePlanItem(id: row.id, name: "\(row.name), \(row.note)",
                                    bytes: ticked ? model.selectedBytes(for: row.id) : row.bytes,
                                    label: model.lossLabel(of: row.sourceID, { $0[keyPath: matches] }),
                                    ready: false, ticked: ticked)
            }
        }
        items += groups.flatMap(\.rows).filter(\.tickable).map { row in
            // Room knows an installer's name and age, not whether it can be had again.
            let label = row.category == .installers ? RoomLossLabel(loss: .unknown)
                : RoomLossLabel.of(model.descriptions.description(of: row.item), model.descriptions.subject(of: row.item))
            return FreePlanItem(id: Self.found + row.id, name: row.item.name, bytes: row.item.bytes, label: label,
                                ready: false, ticked: model.found.isTicked(row))
        }
        return items
    }

    var body: some View {
        let groups = model.foundGroups(folderTrash)
        let plan = FreePlan.make(target: target, items: items(groups))
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            // With Hide on, a goal taken from what is missing would give away how much is free.
            Text(verbatim: hide.masksNow ? "Free up space" : "Free \(RoomFormat.gb(target))")
                .font(RoomTokens.Screen2.sheetTitle).monospacedDigit().accessibilityAddTraits(.isHeader)
            Stepper("Goal", value: Binding(get: { Int(target / 1_000_000_000) }, set: { gigabytes = max(1, $0) }),
                    in: 1...2_000, step: 5)
                .accessibilityValue(hide.masksNow ? "hidden" : RoomFormat.gb(target))
            if model.hasReport {
                VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                    ProgressView(value: min(1, Double(plan.tickedBytes) / Double(max(1, plan.target))))
                        .tint(accent.fill)
                        .opacity(hide.masksNow ? 0 : 1)
                    RoomMaskable(RoomFreePlanWords.progress(plan, format: RoomFormat.gb))
                    if let reach = RoomFreePlanWords.reach(plan, format: RoomFormat.gb) {
                        RoomMaskable(reach).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        section("Matched by Room’s rules", plan.ready, plan: plan, groups: groups)
                        section("Yours to decide", plan.yours, plan: plan, groups: groups)
                    }
                    .padding(.trailing, RoomTokens.Space.inner)
                }
                .frame(height: 320)
                Button("Build folders are on Developer ›") {
                    dismiss()
                    openDeveloper()
                }
                .roomLink(accent)
                Text(RoomFreePlanWords.trashNote)
                    .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
            } else {
                Text(model.isScanning ? "Checking caches…" : "Check caches first. A check only reads.")
                    .foregroundStyle(RoomTokens.Ink.secondary)
            }
            footer(groups)
        }
        .font(RoomTokens.Typography.body)
        .padding(RoomTokens.Space.breath1)
        .frame(width: 560)
        .sheet(item: $review) { review in
            if let folderTrash {
                RoomFolderReviewSheet(review: review, model: folderTrash, stillAllowed: {
                    RoomFoundList.stillTickable(review.requests.map(\.url), in: model.foundGroups(folderTrash))
                }) { receipt in
                    guard let receipt, receipt.movedCount > 0 else { return }
                    model.found.clear()
                    folderMoved(receipt)
                }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ items: [FreePlanItem], plan: FreePlan,
                                      groups: [RoomFoundGroup]) -> some View {
        if !items.isEmpty {
            Text(title).font(RoomTokens.Screen2.listName)
                .padding(.top, RoomTokens.Space.row).padding(.bottom, RoomTokens.Space.tight)
                .accessibilityAddTraits(.isHeader)
            ForEach(items) { item in
                row(item, groups: groups)
                if plan.enoughAt == item.id {
                    Text("Down to here reaches your goal")
                        .font(RoomTokens.Typography.caption.weight(.medium)).foregroundStyle(accent.text)
                        .padding(.vertical, RoomTokens.Space.tight)
                }
            }
        }
    }

    private func row(_ item: FreePlanItem, groups: [RoomFoundGroup]) -> some View {
        // Some entries of a place can be unticked in the review; the dash says so, as it does on Caches.
        let partial = !item.id.hasPrefix(Self.found) && model.partiallySelectedSource(item.id)
        return Button { toggle(item, groups: groups) } label: {
            HStack(spacing: RoomTokens.Space.row) {
                RoomTick(on: item.ticked, partial: partial)
                VStack(alignment: .leading, spacing: 2) {
                    RoomMaskable(item.name, kind: .name).lineLimit(1)
                    Text(item.label.line).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                }
                Spacer(minLength: RoomTokens.Space.row)
                RoomMaskable(RoomFormat.gb(item.bytes)).font(RoomTokens.Screen2.listValue)
            }
            .padding(.vertical, RoomTokens.Space.tight)
            .contentShape(Rectangle())
        }
        .buttonStyle(RoomHoverButtonStyle(cornerRadius: RoomTokens.Radius.row))
        .disabled(!model.canEditSelection)
        .accessibilityValue(item.ticked ? (partial ? "partly chosen" : "chosen") : "not chosen")
        .accessibilityAddTraits(item.ticked ? .isSelected : [])
        .overlay(alignment: .bottom) { Rectangle().fill(RoomTokens.Surface.line).frame(height: 1) }
    }

    private func toggle(_ item: FreePlanItem, groups: [RoomFoundGroup]) {
        guard item.id.hasPrefix(Self.found) else { return model.toggleSelection(id: item.id) }
        let id = String(item.id.dropFirst(Self.found.count))
        if let row = groups.flatMap(\.rows).first(where: { $0.id == id }) { model.found.toggle(row) }
    }

    private func footer(_ groups: [RoomFoundGroup]) -> some View {
        let folders = model.found.chosen(in: groups)
        let folderBytes = folders.reduce(Int64(0)) { $0 + $1.item.bytes }
        return HStack(spacing: RoomTokens.Space.row) {
            Spacer()
            Button("Done") { dismiss() }.roomSecondary().keyboardShortcut(.cancelAction)
            if !model.hasReport {
                Button("Check caches", action: model.scan).disabled(!model.canScan || model.isScanning)
                    .roomPrimary(accent) // one-filled: exclusive with Review, which needs a finished check
            }
            if !folders.isEmpty {
                // Folders and installers are reviewed on their own, with the warnings a folder needs.
                Button(hide.masksNow ? "Review folders…" : "Review folders, \(RoomFormat.gb(folderBytes))…") {
                    review = folderTrash?.review(found: folders.map { (url: $0.item.url, name: $0.item.name, bytes: $0.item.bytes) })
                }
                .roomSecondary()
                .disabled(folderTrash?.canMove != true || !model.canEditSelection)
            }
            if model.canReviewCleanup {
                Button(hide.masksNow ? "Review caches…" : "Review caches, \(RoomFormat.gb(model.selectedBytes))…") {
                    dismiss()
                    reviewCaches()
                }
                .roomPrimary(accent)
            }
        }
    }
}
