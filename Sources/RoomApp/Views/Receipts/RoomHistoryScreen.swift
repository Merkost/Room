import RoomCore
import SwiftUI

/// History's numbers, kept pure for tests: what still waits in Trash and receipts by month. A move frees nothing until
/// Trash is emptied, so the headline is what is still to come back.
nonisolated struct RoomHistoryPresentation: Equatable, Sendable {
    enum Filter: String, Identifiable, CaseIterable, Sendable {
        case all = "All receipts"
        case waiting = "In Trash"
        case restored = "Restored"
        case emptied = "Emptied"
        case unverified = "Check Trash"

        var id: Self { self }
        func includes(_ receipt: RoomActivity) -> Bool {
            switch (self, receipt.standing) {
            case (.all, _), (.waiting, .waiting), (.restored, .restored), (.emptied, .emptied), (.unverified, .adrift): true
            default: false
            }
        }
    }

    struct Month: Equatable, Sendable {
        let start: Date
        let receiptIDs: [UUID]
    }

    let receipts: Int
    let waitingBytes: Int64
    let months: [Month]
    let projected: Int64?
    let hasUnverified: Bool

    static func make(_ activity: [RoomActivity], calendar: Calendar = .current,
                     disk: RoomVolumeCapacity? = nil) -> RoomHistoryPresentation {
        let grouped = Dictionary(grouping: activity) { calendar.dateInterval(of: .month, for: $0.date)?.start ?? $0.date }
        let months = grouped.keys.sorted(by: >).map { start in
            Month(start: start, receiptIDs: grouped[start]!.sorted { $0.date > $1.date }.map(\.id))
        }
        let local = RoomDeveloperBuildFolders.sum(activity.compactMap {
            disk?.includes(device: $0.receiptDevice) == true ? $0.waitingBytes : nil
        })
        return RoomHistoryPresentation(receipts: activity.count, waitingBytes: RoomDeveloperBuildFolders.sum(activity.map(\.waitingBytes)),
            months: months, projected: local > 0 ? disk?.projectedFree(gaining: local, from: disk?.device) : nil,
            hasUnverified: activity.contains { $0.standing == .adrift })
    }

    var headline: RoomHeadline {
        if receipts == 0 {
            return .words(String(localized: "history.empty.headline", defaultValue: "Nothing moved yet", bundle: RoomCopy.bundle))
        }
        if waitingBytes == 0 && hasUnverified { return .words("Check Trash in Finder") }
        return waitingBytes > 0 ? RoomHeadline(figure: RoomFormat.gb(waitingBytes), words: "in Trash") : .words("Nothing left in Trash")
    }

    func supporting(freeBytes: Int64?) -> String {
        if receipts == 0 { return "Anything Room moves goes to Trash first, with a receipt here." }
        if let freeBytes {
            if let projected { return RoomCleanUpList.beforeMove(freeBytes: freeBytes, freeAfter: projected) }
            return RoomReviewReclaim.freeFigure(freeBytes) + " free now"
        }
        if hasUnverified { return "Some items couldn’t be checked" }
        if waitingBytes > 0 { return "Space may return after you empty Trash" }
        return receipts == 1 ? "What Room moved is gone or back in place" : "Everything Room moved is gone or back in place"
    }

    var note: String? { waitingBytes > 0 ? "Restore needs a matching item and a free destination." : nil }
}

/// A pair of scans bracketing a move describes general changes. Claim regrowth only
/// when a measured folder from the receipt grew between two later complete scans.
nonisolated struct RoomReceiptGrowth: Sendable {
    struct Details: Sendable {
        let title: String
        let changes: [RoomOverviewHistoryGrowth]
    }

    private let general: [RoomOverviewHistoryGrowth]
    private let index: [String: (rank: Int, change: RoomOverviewHistoryGrowth)]

    init(usage: [RoomOverviewHistoryGrowth], home: URL) {
        general = RoomOverviewHistoryGrowth.distinct(usage)
        let prefix = home.path + "/"
        index = Dictionary(usage.enumerated().map { (prefix + $0.element.path, ($0.offset, $0.element)) },
                           uniquingKeysWith: { first, _ in first })
    }

    @concurrent static func read(_ earlier: RoomStoredTree?, _ current: RoomStoredTree?, volume: String?,
                                 device: UInt64, home: URL) async -> Self {
        let usage = RoomOverviewHistoryGrowth.ranked(earlier, current, volume: volume, now: .now, device: device)
        return Self(usage: usage, home: home)
    }

    func details(for receipt: RoomActivity, device: UInt64?) -> Details? {
        guard let first = general.first, let device, receipt.receiptDevice == device,
              receipt.restoredCount == 0, receipt.standing != .restored else { return nil }
        if first.covers(receiptDate: receipt.date, receiptDevice: receipt.receiptDevice, measuredDevice: device) {
            return Details(title: "Folder changes", changes: general)
        }
        guard receipt.date < first.comparedFrom else { return nil }
        let moved = Set(receipt.details.compactMap { item -> String? in
            guard item.canRestore, !item.isRestored, item.device == device else { return nil }
            return item.path
        })
        let matching = moved.compactMap { index[$0] }.sorted { $0.rank < $1.rank }.map(\.change)
        guard !matching.isEmpty else { return nil }
        return Details(title: "What grew back?", changes: RoomOverviewHistoryGrowth.distinct(matching))
    }
}

/// History: what still waits in Trash as one dashed room of dots, beside the receipts it came with.
struct RoomHistoryScreen: View {
    let model: RoomViewModel
    /// Every receipt, with what Room last saw of it in Trash.
    let activity: [RoomActivity]
    let insights: RoomInsightsModel
    let folders: RoomFolderTrashModel
    let restore: (RoomActivity) -> Void
    let cleanUp: () -> Void
    var planProgress: RoomSpacePlanProgress?

    private struct GrowthKey: Equatable {
        let revision: UUID?
        let volume: String?
        let device: UInt64?
    }

    @State private var filter = RoomHistoryPresentation.Filter.all
    @State private var openReceipt: UUID?
    @State private var growth: RoomReceiptGrowth?
    @State private var activeGrowth: UUID?
    @Environment(\.roomDisk) private var disk
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomHide) private var hide

    var body: some View {
        let presentation = RoomHistoryPresentation.make(activity, disk: disk)
        let progress = planProgress?.line(in: activity, disk: disk)
        let filters = RoomHistoryPresentation.Filter.allCases.filter { option in
            option == .all || activity.contains(where: option.includes)
        }
        let selected = filters.contains(filter) ? filter : .all
        RoomScreenFrame(headline: presentation.headline, supporting: progress ?? presentation.supporting(freeBytes: disk?.freeBytes),
                        supportingMasked: presentation.receipts > 0, note: presentation.note,
                        headlineAccessory: filters.count > 2 ? AnyView(filterMenu(filters, selected)) : nil,
                        compactHeader: true) {
            if presentation.receipts == 0 {
                RoomEmptyReceipts()
            } else {
                list(presentation.months, filter: selected)
                    .id(selected)
                    .onChange(of: selected) { openReceipt = nil }
            }
        } action: {
            EmptyView()
        }
        .roomDock(dock(presentation.waitingBytes))
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            insights.refreshDiskCapacity()
            await model.refreshHistory()
            await folders.look()
            await model.makeRoomStore?.checkNow()
            await insights.refreshHomeMap()
        }
        .task(id: GrowthKey(revision: insights.sortMapRevision, volume: disk?.volumeID, device: disk?.device)) {
            activeGrowth = nil
            growth = nil
            guard let device = disk?.device else { return }
            let earlier = await insights.previousHomeTreeForHistory()
            guard !Task.isCancelled else { return }
            let result = await RoomReceiptGrowth.read(earlier, insights.homeTree, volume: disk?.volumeID,
                                                      device: device, home: insights.suggestedHome)
            if !Task.isCancelled { growth = result }
        }
        .onChange(of: hide.masksNow) { _, masked in if masked { activeGrowth = nil; openReceipt = nil } }
        .onChange(of: filters) { if !filters.contains(filter) { filter = .all } }
    }

    private func dock(_ waiting: Int64) -> RoomDockAction {
        guard waiting > 0 else {
            return RoomDockAction(title: "Clean Up", hint: "Opens Clean Up, where you pick what goes",
                                  identifier: "RoomHistoryCleanUp", perform: cleanUp)
        }
        return .trash(model.openTrash)
    }

    private func filterMenu(_ filters: [RoomHistoryPresentation.Filter], _ selected: RoomHistoryPresentation.Filter) -> some View {
        Menu {
            Picker("Receipts", selection: $filter) {
                ForEach(filters) { item in Text(item.rawValue).tag(item) }
            }
        } label: {
            Text(selected.rawValue)
        }
        .roomDropdown()
        .accessibilityIdentifier("RoomHistoryFilter")
    }

    private func list(_ months: [RoomHistoryPresentation.Month], filter: RoomHistoryPresentation.Filter) -> some View {
        let byID = Dictionary(activity.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(months, id: \.start) { month in
                    let visible = month.receiptIDs.compactMap { byID[$0] }.filter(filter.includes)
                    if !visible.isEmpty {
                        Text(month.start, format: .dateTime.month(.wide).year())
                            .font(RoomTokens.Screen2.figure)
                            .accessibilityAddTraits(.isHeader)
                            .padding(.top, RoomTokens.Space.inner)
                            .padding(.bottom, RoomTokens.Space.row)
                        ForEach(visible) { receipt in
                            HStack(alignment: .top, spacing: RoomTokens.Space.group) {
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(Self.when(receipt.date)).font(RoomTokens.Typography.bodyStrong)
                                    Text(receipt.date, style: .time).font(RoomTokens.Typography.captionNumeric)
                                        .foregroundStyle(RoomTokens.Ink.secondary)
                                }
                                .frame(width: 110, height: 52, alignment: .trailing)
                                .lineLimit(1)
                                .minimumScaleFactor(0.86)
                                timelinePoint(receipt)
                                explained(receipt)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, RoomTokens.Space.row)
            .padding(.bottom, RoomTokens.Space.group)
        }
        .roomScrollFade()
        .padding(.horizontal, -RoomTokens.Space.row)
    }

    private func timelinePoint(_ receipt: RoomActivity) -> some View {
        Rectangle()
            .fill(RoomTokens.Surface.line2)
            .frame(width: 1)
            .overlay(alignment: .top) {
                Circle()
                    .fill(receipt.waitingBytes > 0 ? accent.text : RoomTokens.Ink.tertiary)
                    .frame(width: 8, height: 8)
                    .padding(3)
                    .background(RoomTokens.Surface.canvas, in: Circle())
                    .padding(.top, 19)
            }
            .accessibilityHidden(true)
    }

    private func explained(_ receipt: RoomActivity) -> some View {
        let entry = model.makeRoomStore?.entry(for: receipt.id)
        return VStack(alignment: .leading, spacing: 0) {
            row(receipt)
            if let note = receipt.stranded ?? receipt.recoveryNote {
                Text(hide.masksNow ? "Turn off Hide to review this receipt." : note)
                    .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    .padding(.bottom, RoomTokens.Space.row)
            }
            // Only when a later complete scan found a new copy at the same place.
            if let back = RoomRegrowthStore.shared.returned(after: receipt) {
                Label(back.label, systemImage: "arrow.uturn.backward")
                    .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                    .help("A later complete scan found it at the same place, rebuilt or downloaded again.")
                    .accessibilityLabel("\(back.label). A later scan found it rebuilt or downloaded again.")
                    .padding(.bottom, RoomTokens.Space.tight)
            }
            if !hide.masksNow, disk?.volumeID == insights.homeTree?.volumeUUID,
               let details = growth?.details(for: receipt, device: disk?.device),
               let first = details.changes.first {
                Button(details.title) { activeGrowth = receipt.id }
                    .font(RoomTokens.Typography.caption).roomLink(accent)
                    .popover(isPresented: Binding(get: { activeGrowth == receipt.id }, set: { if !$0 { activeGrowth = nil } })) {
                        growthDetails(details, first: first)
                    }
            }
            if let entry, RoomShortfall.missing(entry) != nil {
                RoomShortfallView(entry: entry, store: model.makeRoomStore, insights: insights)
                    .padding(.bottom, RoomTokens.Space.inner)
            }
        }
        .padding(.horizontal, RoomTokens.Space.row)
        .roomRowHover()
        .padding(.horizontal, -RoomTokens.Space.row)
    }

    private func growthDetails(_ details: RoomReceiptGrowth.Details, first: RoomOverviewHistoryGrowth) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
            RoomListPart(title: details.title)
            RoomMaskable(first.comparedFrom.formatted(date: .abbreviated, time: .shortened)
                         + " – " + first.measuredAt.formatted(date: .abbreviated, time: .shortened))
                .font(RoomTokens.Typography.caption)
            ForEach(details.changes, id: \.path) { change in
                Button {
                    activeGrowth = nil
                    insights.openHomeLocation(change.path)
                } label: {
                    HStack {
                        RoomMaskable(change.path, kind: .name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        RoomMaskable("+" + RoomFormat.gb(change.bytes))
                        Image(systemName: "chevron.right")
                    }
                }
                .roomLink(accent)
            }
            Text("These scans include changes from other apps.")
                .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
        }
        .padding(RoomTokens.Space.group).frame(width: 380)
    }

    /// Restore sits at the end of the row; a receipt that cannot come back says why in the quiet ink.
    private func row(_ receipt: RoomActivity) -> some View {
        let waiting = receipt.waitingBytes
        return HStack(spacing: RoomTokens.Space.group) {
            RoomQuietTile(glyph: receipt.namesFiles ? .diskMap : .caches)
            Button { openReceipt = receipt.id } label: {
                HStack(spacing: RoomTokens.Space.tight) {
                    RoomMaskable(receipt.title, kind: .name)
                    if !hide.masksNow { Image(systemName: "chevron.right").font(RoomTokens.Typography.micro) }
                }
                .font(RoomTokens.Screen2.listName)
                .lineLimit(1)
                .foregroundStyle(waiting > 0 ? RoomTokens.Ink.graphite : RoomTokens.Ink.secondary)
            }
            .buttonStyle(.plain)
            .disabled(hide.masksNow)
            .accessibilityHint("Show receipt details")
            .popover(isPresented: Binding(get: { openReceipt == receipt.id && !hide.masksNow },
                                          set: { if !$0 { openReceipt = nil } })) {
                if !hide.masksNow { receiptDetails(receipt) }
            }
            Spacer(minLength: 0)
            RoomMaskable(RoomFormat.gb(waiting > 0 ? waiting : receipt.bytes))
                .font(RoomTokens.Screen2.listValue)
                .foregroundStyle(waiting > 0 ? RoomTokens.Ink.graphite : RoomTokens.Ink.secondary)
                .fixedSize()
            Group {
                if let title = receipt.restoreTitle {
                    Button(hide.masksNow ? "Review" : title) { restore(receipt) }
                        .roomLink(accent)
                        .disabled(hide.masksNow || model.isScanning || model.isWorking || folders.isMoving)
                        .accessibilityLabel(hide.masksNow ? "Restore receipt" : "Restore \(receipt.title)")
                } else {
                    Text(Self.settledWord(receipt)).foregroundStyle(RoomTokens.Ink.tertiary)
                }
            }
            .font(RoomTokens.Typography.bodyStrong)
            .frame(minWidth: 94, alignment: .trailing)
        }
        .frame(minHeight: 52)
    }

    private func receiptDetails(_ receipt: RoomActivity) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
            Text(receipt.title).font(RoomTokens.Typography.section)
            Text(receipt.date, format: .dateTime.day().month(.wide).year().hour().minute())
                .foregroundStyle(RoomTokens.Ink.secondary)
            if !receipt.details.isEmpty {
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: RoomTokens.Space.inner) {
                        ForEach(receipt.details) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name).font(RoomTokens.Typography.bodyStrong)
                                Text(item.path).textSelection(.enabled).foregroundStyle(RoomTokens.Ink.secondary)
                                if !item.message.isEmpty { Text(item.message) }
                            }
                        }
                    }
                }
                .frame(maxHeight: 260).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Text(Self.settledWord(receipt))
                Spacer()
                Text("\(RoomFormat.gb(receipt.bytes)) moved").monospacedDigit()
            }
        }
        .font(RoomTokens.Typography.caption)
        .padding(RoomTokens.Space.group)
        .frame(width: 380, alignment: .leading)
    }

    static func settledWord(_ receipt: RoomActivity) -> String {
        switch receipt.standing {
        case .restored: "Restored"
        case .emptied: "Emptied"
        case .waiting: "In Trash"
        case .adrift: "Check Trash"
        }
    }

    static func when(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: date, to: Date()).day, days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(.dateTime.day().month(.wide))
    }
}

/// What waits in Trash: the room Clean Up filled, still dashed because the space is not back. Pointing at a receipt
/// lights its dots.
struct RoomTrashRoom: View {
    let receipts: [RoomActivity]
    let pointed: UUID?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RoomTokens.Screen2.planRadius)
        let unit = RoomCleanUpStage.unit(for: receipts.reduce(0) { $0 + $1.waitingBytes })
        let parts = receipts.map { (id: $0.id, color: Self.color($0), dots: max(1, Int(($0.waitingBytes + unit / 2) / unit))) }
        let at = receipts.first { $0.id == pointed }
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            VStack(alignment: .leading, spacing: 1) {
                Group {
                    if let at {
                        RoomMaskable(at.title, kind: .name)
                    } else {
                        Text(receipts.isEmpty ? "Nothing waiting" : "Waiting in Trash")
                    }
                }
                .font(RoomTokens.Typography.bodyStrong).foregroundStyle(RoomTokens.Ink.graphite)
                if !receipts.isEmpty {
                    RoomMaskable(at.map { RoomFormat.gb($0.waitingBytes) } ?? "Each dot is \(RoomFormat.gb(unit))")
                        .font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                }
            }
            .lineLimit(1)
            Canvas { context, size in
                guard !parts.isEmpty else { return }
                let pitch = Self.pitch(parts.map(\.dots), in: size)
                let columns = RoomCleanUpStage.grid(size, pitch: pitch).columns
                let d = pitch * RoomCleanUpStage.fill * 2
                let across = columns > 1 ? (size.width - d) / CGFloat(columns - 1) : pitch
                var top: CGFloat = 0
                for part in parts {
                    let color = at == nil || at?.id == part.id ? part.color : part.color.opacity(RoomTokens.CleanUp.staying)
                    for index in 0..<part.dots {
                        let rect = CGRect(x: CGFloat(index % columns) * across, y: top + CGFloat(index / columns) * pitch, width: d, height: d)
                        context.fill(Path(ellipseIn: rect), with: .color(color))
                    }
                    top += (CGFloat((part.dots - 1) / columns + 1) + Self.gap) * pitch
                }
            }
        }
        .padding(RoomTokens.Screen2.planPad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { shape.strokeBorder(RoomTokens.Ink.tertiary, style: StrokeStyle(lineWidth: 1.5, dash: RoomTokens.CleanUp.dash)) }
        .accessibilityElement(children: .combine)
    }

    /// Between two receipts, in rows.
    private static let gap: CGFloat = 0.6

    /// The widest spacing at which every receipt fits with rows of its own.
    static func pitch(_ dots: [Int], in size: CGSize) -> CGFloat {
        let range = RoomTokens.CleanUp.trashPitch
        return stride(from: range.upperBound, to: range.lowerBound, by: -0.25).first { pitch in
            let columns = RoomCleanUpStage.grid(size, pitch: pitch).columns
            let rows = dots.reduce(0) { $0 + ($1 - 1) / columns + 1 }
            return (CGFloat(rows) + gap * CGFloat(dots.count - 1)) * pitch <= size.height
        } ?? range.lowerBound
    }

    private static func color(_ receipt: RoomActivity) -> Color {
        (receipt.namesFiles ? RoomTokens.Kind.documents : .developer).mark
    }
}

/// The shape of a receipt before there is one: planned lines, no name, size or date.
private struct RoomEmptyReceipts: View {
    @Environment(\.roomAccent) private var accent

    var body: some View {
        VStack(spacing: RoomTokens.Space.group) {
            RoomGlyphView(glyph: .history, size: 56, weight: 1).foregroundStyle(accent.text)
            Text("Restore items here while they’re in Trash.")
                .font(RoomTokens.Typography.lead)
                .foregroundStyle(RoomTokens.Ink.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
