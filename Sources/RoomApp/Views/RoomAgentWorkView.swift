#if !ROOM_APP_STORE
import RoomCore
import SwiftUI

/// Worktree words under Hide. Names, branches, paths, commits, PIDs and free-form messages are replaced;
/// what a risk is, and what stays for recovery, is still said.
nonisolated enum RoomAgentWorkWords {
    static func name(_ name: String, hidden: Bool) -> String { hidden ? "Name hidden" : name }

    static func path(_ path: String, hidden: Bool) -> String { hidden ? "Location hidden" : path }

    static func branch(_ branch: String?, head: String?, hidden: Bool) -> String {
        guard let branch else { return head == nil ? "Branch unavailable" : "Detached HEAD" }
        return hidden ? "Branch hidden" : branch
    }

    static func head(_ head: String, hidden: Bool) -> String { hidden ? "HEAD hidden" : "HEAD \(head)" }

    static func process(name: String?, pid: Int32, hidden: Bool) -> String {
        hidden ? "Process · PID hidden" : "\(name ?? "Process") · PID \(pid)"
    }

    static func rowLabel(title: String, size: String, processes: Int, hidden: Bool) -> String {
        let linked = "\(processes) linked \(processes == 1 ? "process" : "processes")"
        return hidden ? "Inspect worktree, name hidden, size hidden, \(linked)"
            : "Inspect worktree \(title), \(size), \(linked)"
    }

    static func restoreLabel(_ name: String, hidden: Bool) -> String {
        hidden ? "Restore worktree, name hidden" : "Restore \(name)"
    }

    /// A scan note can quote a file name.
    static func issue(_ message: String, hidden: Bool) -> String {
        hidden ? "Room could not check this safely. Turn Hide off to read why." : message
    }

    /// A receipt's detail can be a system error that quotes a file name.
    static func receiptDetail(_ detail: String, status: AgentWorkReceiptStatus, hidden: Bool) -> String {
        guard hidden else { return detail }
        return switch status {
        case .pending: "The operation is not finished. Its recovery record is kept."
        case .trashed: "In Trash. The branch and locked Git entry remain for recovery. Restore with Room."
        case .restored: "The worktree is at its original location."
        case .failed: "The operation failed. Turn Hide off to read why."
        case .needsAttention: "Recovery needs attention. Keep the Git lock and turn Hide off to read what to do."
        }
    }

    static func statusMessage(_ message: String, hidden: Bool) -> String {
        hidden ? "Worktree status changed. Turn Hide off to read it." : message
    }

    static func errorMessage(_ message: String, hidden: Bool) -> String {
        hidden ? "Room could not finish that. Keep the worktree and turn Hide off to read why." : message
    }

    /// The folder panel asking for temporary write access.
    static func grantMessage(path: String, hidden: Bool) -> String {
        let choose = hidden ? "Choose the folder this panel opens in." : "Choose exactly \(path)."
        return "\(choose) This is temporary write access for the reviewed operation. Allowing access does not move files."
    }
}

struct RoomAgentWorkView: View {
    @Bindable var model: AgentWorkModel
    let memoryReport: MemoryReport?
    @State private var sheet: AgentWorkSheet?
    @State private var queuedReview: AgentWorkItem?
    @State private var showingAllHistory = false
    @State private var query = ""
    @State private var owner: AgentWorkOwner?
    @State private var reviewStatus = ReviewStatus.all
    @Environment(\.roomHide) private var hide
    private var hidden: Bool { hide.masksNow }

    private enum ReviewStatus: String, CaseIterable {
        case all = "All", ready = "Ready", held = "Held"
    }

    var body: some View {
        let items = model.items
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Worktrees").font(.system(size: 15, weight: .semibold))
                    Text("Link agent work to disk use and observed processes.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Button { model.addProject() } label: {
                    Label("Add project", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.glass).tint(nil)
                .disabled(model.isWorking || model.isScanning || model.verifyingID != nil)
                .accessibilityIdentifier("RoomAgentWorkAddProjectButton")

                // Scanning belongs to Developer's one button; only a remote check keeps its own Stop here.
                if model.verifyingID != nil {
                    Button { model.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                        .roomSecondary()
                        .accessibilityIdentifier("RoomAgentWorkStopButton")
                }
            }
            .font(.system(size: 13))

            if model.isScanning {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    if let progress = model.progress {
                        Text("\(progress.inspectedCount) inspected")
                            .fixedSize()
                        Text(RoomAgentWorkWords.path(progress.currentPath, hidden: hidden))
                            .lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .help(RoomAgentWorkWords.path(progress.currentPath, hidden: hidden))
                    } else {
                        Text("Reading local worktree metadata…")
                    }
                }
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }

            if items.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.isScanning ? "Looking for local agent work." : "Bring work into view.")
                        .font(.system(size: 15, weight: .medium))
                    Text("Scan all or add a repository. Remote verification runs only when you request it.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: 130, alignment: .leading)
            } else {
                worktreeFilters
                let visible = matching(items)
                if visible.isEmpty {
                    Text("No worktrees match these filters.")
                        .font(RoomTokens.Typography.body)
                        .foregroundStyle(RoomTokens.Ink.secondary)
                }
                LazyVStack(spacing: 8) {
                    ForEach(visible) { item in
                        AgentWorkRow(item: item, verifying: model.verifyingID == item.id,
                                     disabled: model.isWorking || model.isScanning || model.verifyingID != nil,
                                     verificationUnavailableReason: model.verificationUnavailableReason(for: item),
                                     inspect: { sheet = .details(item) },
                                     verify: {
                                         if model.verificationUnavailableReason(for: item) != nil { model.scan() }
                                         else { model.verify(item) }
                                     },
                                     review: { sheet = .cleanup(item) })
                    }
                }
            }

            if let report = model.report {
                if report.isPartial || report.cancelled {
                    Label("Partial scan. Unverified work stays held.", systemImage: "info.circle")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                if !report.issues.isEmpty {
                    DisclosureGroup("\(report.issues.count) scan \(report.issues.count == 1 ? "note" : "notes")") {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(Array(report.issues.prefix(20))) { issue in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(RoomAgentWorkWords.issue(issue.message, hidden: hidden)).font(.system(size: 13))
                                    Text(RoomAgentWorkWords.path(issue.url.path, hidden: hidden))
                                        .font(.system(size: 12)).foregroundStyle(.secondary)
                                        .lineLimit(2).truncationMode(.middle)
                                        .help(RoomAgentWorkWords.path(issue.url.path, hidden: hidden))
                                }
                            }
                            if report.issues.count > 20 {
                                Text("\(report.issues.count - 20) additional \(report.issues.count - 20 == 1 ? "note" : "notes")")
                                    .font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.top, 10)
                    }
                    .font(.system(size: 13))
                }
            }

            if !model.receipts.isEmpty { history }
            AgentWorkFeedback(model: model)
        }
        .task { await model.refreshHistory() }
        .sheet(item: $sheet, onDismiss: sheetDismissed) { selected in
            switch selected {
            case .details(let item):
                AgentWorkDetailSheet(model: model, initialItem: item, memoryReport: memoryReport) { current in
                    queuedReview = current
                    sheet = nil
                }
            case .cleanup(let item):
                AgentWorkCleanupSheet(model: model, item: item)
            case .restore(let receipt):
                AgentWorkRestoreSheet(model: model, receipt: receipt)
            }
        }
    }

    private var worktreeFilters: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: RoomTokens.Space.inner) { worktreeSearch; worktreePickers }
            VStack(alignment: .leading, spacing: RoomTokens.Space.row) { worktreeSearch; worktreePickers }
        }
    }

    /// Not offered under Hide: the typed words are a name, and matches would confirm one.
    @ViewBuilder private var worktreeSearch: some View {
        if !hidden {
            TextField("Find a worktree", text: $query)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 120, idealWidth: 220, maxWidth: 280)
        }
    }

    private var worktreePickers: some View {
        HStack(spacing: RoomTokens.Space.row) {
            Picker("Owner", selection: $owner) {
                Text("All owners").tag(nil as AgentWorkOwner?)
                ForEach([AgentWorkOwner.codex, .claude, .project], id: \.self) {
                    Text(ownerTitle($0)).tag(Optional($0))
                }
            }
            .labelsHidden()
            .fixedSize()
            Picker("Review status", selection: $reviewStatus) {
                ForEach(ReviewStatus.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        }
    }

    private func matching(_ items: [AgentWorkItem]) -> [AgentWorkItem] {
        let search = hidden ? "" : query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            guard owner == nil || owner == item.owner else { return false }
            if !search.isEmpty {
                guard [item.title, item.url.path, branchTitle(item, hidden: false)].contains(where: {
                    $0.localizedCaseInsensitiveContains(search)
                }) else { return false }
            }
            guard reviewStatus != .all else { return true }
            let ready = item.canReviewForCleanup && item.pushVerification.checkedAt != nil
                && item.pushVerification.head == item.head && model.verificationUnavailableReason(for: item) == nil
            return ready == (reviewStatus == .ready)
        }
    }

    private var history: some View {
        DisclosureGroup("Worktree activity · \(model.receipts.count)") {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(Array(model.receipts.prefix(showingAllHistory ? .max : 10))) { receipt in
                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            RoomMaskable(receipt.originalURL.lastPathComponent, kind: .name)
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(1).truncationMode(.middle)
                            Text(receiptStatus(receipt.status))
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                            Text(RoomAgentWorkWords.receiptDetail(receipt.detail, status: receipt.status, hidden: hidden))
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if receipt.status == .trashed || receipt.status == .needsAttention {
                            Button("Restore") { sheet = .restore(receipt) }
                                .buttonStyle(.glass).tint(nil)
                                .disabled(model.isWorking || model.isScanning)
                                .accessibilityLabel(RoomAgentWorkWords.restoreLabel(receipt.originalURL.lastPathComponent,
                                                                                    hidden: hidden))
                        }
                    }
                }
                if model.receipts.count > 10 {
                    Button(showingAllHistory ? "Show fewer" : "Show all \(model.receipts.count) records") {
                        showingAllHistory.toggle()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("RoomAgentWorkHistoryExpansion")
                }
            }
            .padding(.top, 12)
        }
        .font(.system(size: 13))
    }

    private func sheetDismissed() {
        model.discardReview()
        if let next = queuedReview {
            queuedReview = nil
            sheet = .cleanup(next)
        }
    }
}

private struct AgentWorkRow: View {
    let item: AgentWorkItem
    let verifying: Bool
    let disabled: Bool
    let verificationUnavailableReason: String?
    let inspect: () -> Void
    let verify: () -> Void
    let review: () -> Void
    @Environment(\.roomHide) private var hide

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: inspect) {
                HStack(spacing: 14) {
                    Image(systemName: ownerSymbol(item.owner))
                        .font(.system(size: 20)).foregroundStyle(.secondary)
                        .frame(width: 25)
                    VStack(alignment: .leading, spacing: 4) {
                        RoomMaskable(item.title, kind: .name).font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1).truncationMode(.middle)
                        Text("\(ownerTitle(item.owner)) · \(branchTitle(item, hidden: hide.masksNow))")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 4) {
                        RoomMaskable("\(item.isPartial ? "≥ " : "")\(RoomFormat.gb(item.allocatedBytes))")
                            .font(.system(size: 14, weight: .medium)).monospacedDigit()
                        Text("\(item.processIDs.count) linked \(item.processIDs.count == 1 ? "PID" : "PIDs")")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(RoomAgentWorkWords.path(item.url.path, hidden: hide.masksNow))
            .accessibilityLabel(RoomAgentWorkWords.rowLabel(title: item.title, size: RoomFormat.gb(item.allocatedBytes),
                                                            processes: item.processIDs.count, hidden: hide.masksNow))

            HStack(spacing: 10) {
                if verifying { ProgressView().controlSize(.mini) }
                Text(verifying ? "Verifying remote…" : verificationUnavailableReason == nil
                     ? verificationTitle(item.pushVerification) : "Rescan needed")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                if !item.heldReasons.isEmpty {
                    Text("· \(item.heldReasons.count) \(item.heldReasons.count == 1 ? "hold" : "holds")")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                if let verificationUnavailableReason {
                    Button("Rescan", action: verify)
                        .buttonStyle(.glass).tint(nil)
                        .disabled(disabled)
                        .help(verificationUnavailableReason)
                } else if item.canReviewForCleanup {
                    Button("Review tree", action: review)
                        .buttonStyle(.glass).tint(nil)
                        .disabled(disabled)
                } else {
                    Button("Verify remote", action: verify)
                        .buttonStyle(.glass).tint(nil)
                        .disabled(disabled)
                        .help("Contact this checkout’s configured remote to verify its current commit. This does not mark the work finished.")
                }
            }
            .font(.system(size: 12))
        }
        .padding(12)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct AgentWorkDetailSheet: View {
    @Bindable var model: AgentWorkModel
    let initialItem: AgentWorkItem
    let memoryReport: MemoryReport?
    let review: (AgentWorkItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomHide) private var hide

    private var item: AgentWorkItem { model.items.first { $0.id == initialItem.id } ?? initialItem }
    private var associations: [AgentWorkProcessAssociation] {
        model.report?.processAssociations.filter { $0.worktreeID == item.id } ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            RoomSheetHeading(title: RoomAgentWorkWords.name(item.title, hidden: hide.masksNow),
                             subtitle: "\(ownerTitle(item.owner)) · \(branchTitle(item, hidden: hide.masksNow))")
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                RoomMaskable("\(item.isPartial ? "≥ " : "")\(RoomFormat.gb(item.allocatedBytes))")
                    .font(RoomType.figure(34))
                Text("allocated on disk").font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    remoteProof
                    heldReasons
                    processLinks
                    DisclosureGroup("Git and locations") {
                        VStack(alignment: .leading, spacing: 12) {
                            AgentWorkPath(label: "Checkout", url: item.url)
                            if let url = item.repositoryURL { AgentWorkPath(label: "Repository", url: url) }
                            if let url = item.gitAdminURL { AgentWorkPath(label: "Git metadata", url: url) }
                            if let head = item.head {
                                Text(RoomAgentWorkWords.head(head, hidden: hide.masksNow)).font(.system(size: 12)).textSelection(.enabled)
                            }
                            Text("\(item.changedCount) changed · \(item.untrackedCount) untracked · \(item.ignoredCount) ignored")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                            if let activity = item.lastActivityAt {
                                Text("Last activity \(activity, style: .relative) ago. Age does not establish that work is finished.")
                                    .font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.top, 10)
                    }
                    .font(.system(size: 13, weight: .medium))
                    AgentWorkFeedback(model: model)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .frame(maxHeight: 350)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))

            HStack {
                Button("Done") { dismiss() }
                    .buttonStyle(.glass).tint(nil).keyboardShortcut(.cancelAction)
                    .disabled(model.isWorking)
                Spacer()
                if item.canReviewForCleanup, model.verificationUnavailableReason(for: item) == nil {
                    Button("Review this tree") { review(item) }
                        .buttonStyle(.glassProminent)
                        .disabled(model.isWorking || model.isScanning || model.verifyingID != nil)
                }
            }
            .controlSize(.large)
        }
        .padding(28).frame(width: 620)
        .interactiveDismissDisabled(model.isWorking)
    }

    private var remoteProof: some View {
        let reason = model.verificationUnavailableReason(for: item)
        return VStack(alignment: .leading, spacing: 8) {
            Text(reason == nil ? verificationTitle(item.pushVerification) : "Rescan needed")
                .font(.system(size: 14, weight: .medium))
            if let reason {
                Text(reason).font(RoomTokens.Typography.caption).foregroundStyle(.secondary)
                Button("Rescan Worktrees") { dismiss(); model.scan() }
                    .buttonStyle(.glass).tint(nil)
                    .disabled(model.isWorking || model.isScanning || model.verifyingID != nil)
            } else {
                Text(item.pushVerification.detail)
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let checked = item.pushVerification.checkedAt {
                    Text("Checked \(checked, style: .relative) ago")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Button(model.verifyingID == item.id ? "Stop verification" : "Verify remote") {
                    if model.verifyingID == item.id { model.stop() } else { model.verify(item) }
                }
                .buttonStyle(.glass).tint(nil)
                .disabled(model.verifyingID != item.id && !model.canVerify(item))
            }
            Text(isLocalProof(item.pushVerification)
                 ? "This proof checks a local remote and does not establish an off-device backup. A verified commit does not show that work is finished."
                 : "Verification explicitly contacts the configured remote. A verified commit does not show that work is finished.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var heldReasons: some View {
        if !item.heldReasons.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("What holds this tree").font(.system(size: 14, weight: .medium))
                ForEach(Array(item.heldReasons.enumerated()), id: \.offset) { reason in
                    Label(reason.element, systemImage: "lock.shield")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var processLinks: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Observed processes").font(.system(size: 14, weight: .medium))
            if item.processIDs.isEmpty {
                Text("No process link was observed. This does not prove the work is finished.")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            } else {
                ForEach(Array(Set(item.processIDs)).sorted(), id: \.self) { pid in
                    let association = associations.first { $0.processID == pid }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(RoomAgentWorkWords.process(name: association?.processName, pid: pid, hidden: hide.masksNow))
                            .font(.system(size: 13, weight: .medium))
                        Text(association?.detail ?? "Association details unavailable.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                Text("Process links come from the worktree scan. The memory sample is separate; Room does not assign a RAM total to this worktree.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct AgentWorkCleanupSheet: View {
    @Bindable var model: AgentWorkModel
    let item: AgentWorkItem
    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomHide) private var hide
    @State private var confirmsFinished = false
    @State private var prepared = false
    @State private var needsRecheck = false

    private var canMove: Bool {
        prepared && confirmsFinished && model.reviewLocations.count == 2 && model.allLocationsGranted && !model.isWorking
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            RoomSheetHeading(title: "Review one worktree.",
                             subtitle: RoomAgentWorkWords.name(item.title, hidden: hide.masksNow))
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                RoomMaskable(RoomFormat.gb(item.allocatedBytes)).font(RoomType.figure(34))
                Text("to move to Trash").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    AgentWorkPath(label: "Checkout", url: item.url)
                    Text("The verified remote commit and local checks are revalidated before this checkout moves. Its linked Git metadata is retained for recovery.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Toggle("I’ve finished this worktree and no longer need this checkout.", isOn: $confirmsFinished)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 13))
                        .disabled(model.isWorking || !prepared)
                        .accessibilityIdentifier("RoomAgentWorkFinishedAttestation")

                    if needsRecheck {
                        Button("Review again") { Task { await checkReview() } }
                            .buttonStyle(.glass).tint(nil)
                            .disabled(model.isWorking)
                            .accessibilityIdentifier("RoomAgentWorkReviewAgainButton")
                    } else if !prepared {
                        ProgressView("Checking review…").controlSize(.small)
                    } else {
                        AgentWorkPermissions(model: model, restoring: false)
                    }
                    AgentWorkFeedback(model: model)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .frame(maxHeight: 340)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))

            HStack {
                Button("Cancel") { dismiss() }
                    .buttonStyle(.glass).tint(nil).keyboardShortcut(.cancelAction)
                    .disabled(model.isWorking)
                Spacer()
                if model.isWorking { ProgressView().controlSize(.small) }
                Button {
                    Task {
                        if await model.moveToTrash(item, confirmsFinished: confirmsFinished) {
                            dismiss()
                        } else {
                            prepared = false
                            confirmsFinished = false
                            needsRecheck = true
                        }
                    }
                } label: {
                    Label("Move to Trash", systemImage: "trash")
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canMove)
                .accessibilityIdentifier("RoomAgentWorkMoveToTrashButton")
            }
            .controlSize(.large)
        }
        .padding(28).frame(width: 620)
        .interactiveDismissDisabled(model.isWorking)
        .task(id: item.id) { await checkReview() }
    }

    private func checkReview() async {
        prepared = false
        needsRecheck = false
        confirmsFinished = false
        await model.prepareReview(item)
        prepared = model.reviewLocations.count == 2
        needsRecheck = !prepared
    }
}

private struct AgentWorkRestoreSheet: View {
    @Bindable var model: AgentWorkModel
    let receipt: AgentWorkReceipt
    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomHide) private var hide
    @State private var prepared = false
    @State private var needsRecheck = false

    private var canRestore: Bool {
        prepared && model.reviewLocations.count == 2 && model.allLocationsGranted && !model.isWorking
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            RoomSheetHeading(title: "Restore this worktree.",
                             subtitle: RoomAgentWorkWords.name(receipt.originalURL.lastPathComponent, hidden: hide.masksNow))
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    AgentWorkPath(label: "Restore to", url: receipt.originalURL)
                    Text("Room checks the checkout and its Git metadata before restoring. A new or changed destination is kept; it is never overwritten.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if needsRecheck {
                        Button("Check again") { Task { await checkRecovery() } }
                            .buttonStyle(.glass).tint(nil)
                            .disabled(model.isWorking)
                            .accessibilityIdentifier("RoomAgentWorkRestoreCheckAgainButton")
                    } else if !prepared {
                        ProgressView("Checking recovery…").controlSize(.small)
                    } else {
                        AgentWorkPermissions(model: model, restoring: true)
                    }
                    AgentWorkFeedback(model: model)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .frame(maxHeight: 340)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))

            HStack {
                Button("Cancel") { dismiss() }
                    .buttonStyle(.glass).tint(nil).keyboardShortcut(.cancelAction)
                    .disabled(model.isWorking)
                Spacer()
                if model.isWorking { ProgressView().controlSize(.small) }
                Button("Restore") {
                    Task {
                        if await model.restoreReviewed(receipt) {
                            dismiss()
                        } else {
                            prepared = false
                            needsRecheck = true
                        }
                    }
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canRestore)
                .accessibilityIdentifier("RoomAgentWorkRestoreButton")
            }
            .controlSize(.large)
        }
        .padding(28).frame(width: 620)
        .interactiveDismissDisabled(model.isWorking)
        .task(id: receipt.id) { await checkRecovery() }
    }

    private func checkRecovery() async {
        prepared = false
        needsRecheck = false
        await model.prepareRestore(receipt)
        prepared = model.reviewLocations.count == 2
        needsRecheck = !prepared
    }
}

private struct AgentWorkPermissions: View {
    @Bindable var model: AgentWorkModel
    let restoring: Bool
    @Environment(\.roomHide) private var hide

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Folder access").font(.system(size: 14, weight: .medium))
            Text("Allowing access does not move files.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            ForEach(Array(model.reviewLocations.enumerated()), id: \.element.path) { indexed in
                let url = indexed.element
                let isGitMetadata = indexed.offset > 0
                HStack(alignment: .center, spacing: 16) {
                    AgentWorkPath(label: isGitMetadata ? "Git metadata" : restoring ? "Destination parent" : "Checkout", url: url)
                    Spacer(minLength: 0)
                    if model.grantedLocations.contains(url.path) {
                        Label("Allowed", systemImage: "checkmark.circle")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize()
                    } else {
                        Button(isGitMetadata ? "Allow Git metadata" : restoring ? "Allow destination parent" : "Allow checkout") {
                            Task { await model.allow(url, hidden: hide.masksNow) }
                        }
                        .buttonStyle(.glass).tint(nil)
                        .disabled(model.isWorking)
                        .fixedSize()
                    }
                }
            }
        }
    }
}

private struct AgentWorkPath: View {
    let label: String
    let url: URL
    @Environment(\.roomHide) private var hide

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            Text(RoomAgentWorkWords.path(url.path, hidden: hide.masksNow))
                .font(.system(size: 12))
                .lineLimit(2).truncationMode(.middle)
                .textSelection(.enabled)
                .help(RoomAgentWorkWords.path(url.path, hidden: hide.masksNow))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AgentWorkFeedback: View {
    @Bindable var model: AgentWorkModel
    @Environment(\.roomHide) private var hide

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = model.statusMessage, !message.isEmpty {
                Text(RoomAgentWorkWords.statusMessage(message, hidden: hide.masksNow))
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = model.errorMessage, !message.isEmpty {
                Label(RoomAgentWorkWords.errorMessage(message, hidden: hide.masksNow), systemImage: "exclamationmark.circle")
                    .font(.system(size: 13)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private enum AgentWorkSheet: Identifiable {
    case details(AgentWorkItem)
    case cleanup(AgentWorkItem)
    case restore(AgentWorkReceipt)

    var id: String {
        switch self {
        case .details(let item): "details:\(item.id)"
        case .cleanup(let item): "cleanup:\(item.id)"
        case .restore(let receipt): "restore:\(receipt.id)"
        }
    }
}

private func ownerTitle(_ owner: AgentWorkOwner) -> String {
    switch owner { case .codex: "Codex"; case .claude: "Claude"; case .project: "Project" }
}

private func ownerSymbol(_ owner: AgentWorkOwner) -> String {
    switch owner { case .codex: "terminal"; case .claude: "sparkles"; case .project: "folder" }
}

private func branchTitle(_ item: AgentWorkItem, hidden: Bool) -> String {
    RoomAgentWorkWords.branch(item.branch, head: item.head, hidden: hidden)
}

private func isLocalProof(_ verification: AgentWorkPushVerification) -> Bool {
    verification.remoteName?.hasPrefix("Local remote") == true
}

private func verificationTitle(_ verification: AgentWorkPushVerification) -> String {
    switch verification.state {
    case .notChecked: "Remote unchecked"
    case .verified: isLocalProof(verification) ? "Local remote verified" : "Remote verified"
    case .unavailable: "Remote unavailable"
    case .mismatch: "Remote differs"
    }
}

private func receiptStatus(_ status: AgentWorkReceiptStatus) -> String {
    switch status {
    case .pending: "Recovery record pending"
    case .trashed: "In Trash"
    case .restored: "Restored"
    case .failed: "Operation failed"
    case .needsAttention: "Recovery needs attention"
    }
}

#endif
