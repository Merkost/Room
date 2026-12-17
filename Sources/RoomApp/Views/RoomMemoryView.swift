import AppKit
import RoomCore
import SwiftUI

struct RoomMemoryView: View {
    @Bindable var insights: RoomInsightsModel
    @Bindable var memoryActions: MemoryActionsModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.roomAccent) private var accent
    @Environment(\.roomMotion) private var motion
    @Environment(\.roomHide) private var hide
    @State private var showingIssues = false
    #if !ROOM_APP_STORE
    @State private var quitReview: MemoryQuitReview?
    #endif

    var body: some View {
        let words = RoomMemoryWords.make(usedBytes: insights.memoryReport?.usedBytes,
                                         totalBytes: insights.memoryReport?.totalBytes,
                                         pressureRaw: insights.memoryReport?.pressure.rawValue)
        RoomScreenFrame(headline: words.headline, supporting: supporting(words), note: swap, noteMasked: true) {
            if let report = insights.memoryReport {
                RoomPictureAndList { picture(report) } list: { _ in list(report) }
            }
        } action: {
            EmptyView()
        }
        .roomDock(dockMain)
        .animation(motion.animation(RoomTokens.Motion.standard, fallback: nil), value: memoryActions.selectedCount)
        .task {
            memoryActions.refresh(from: insights.memoryReport)
            if insights.memoryReport == nil { insights.scanMemory() }
        }
        .onChange(of: scenePhase, initial: true) { _, _ in updateMonitoring() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { notification in
            guard let window = notification.object as? NSWindow,
                  window.identifier == RoomApplicationDelegate.primaryWindowID else { return }
            updateMonitoring(in: window)
        }
        .onDisappear { insights.setMemoryActive(false) }
        .onChange(of: insights.memoryReport?.id) { _, _ in memoryActions.refresh(from: insights.memoryReport) }
        .sheet(isPresented: $showingIssues) { RoomScanIssuesSheet(issues: insights.memoryReport?.issues.map { .init(reason: $0) } ?? []) }
        #if !ROOM_APP_STORE
        .sheet(item: $quitReview) { review in
            MemoryQuitReviewSheet(review: review, isApplying: memoryActions.isApplying,
                cancel: { quitReview = nil }, request: {
                    Task {
                        await memoryActions.apply(review: review)
                        quitReview = nil
                        insights.scanMemory()
                    }
                })
            .interactiveDismissDisabled(memoryActions.isApplying)
        }
        #endif
    }

    private var dockMain: RoomDockAction {
        #if ROOM_APP_STORE
        return RoomDockAction(title: "Refresh", symbol: "arrow.clockwise", filled: false, enabled: !insights.isScanningMemory,
                              identifier: "RoomMemoryRefresh", perform: insights.scanMemory)
        #else
        let count = memoryActions.selectedCount
        return RoomDockAction(title: count == 0 ? "Tick apps to quit" : "Quit \(count) \(count == 1 ? "app" : "apps")",
                              enabled: !memoryActions.isApplying, waiting: count == 0,
                              hint: count == 0 ? nil : "Opens a review. Nothing is forced to close",
                              identifier: "RoomMemoryQuit",
                              stamp: memoryActions.selection.sorted().map(String.init).joined(separator: ",")) {
            quitReview = memoryActions.review()
        }
        #endif
    }

    private func updateMonitoring(in window: NSWindow? = nil) {
        let primary = window ?? NSApp?.windows.first { $0.identifier == RoomApplicationDelegate.primaryWindowID }
        let visible = primary?.occlusionState.contains(.visible) ?? true
        insights.setMemoryActive(scenePhase == .active && visible)
    }

    /// How pressure went while there are readings to say so, otherwise how it is.
    private func supporting(_ words: RoomMemoryWords) -> String {
        let samples = insights.memorySamples.samples
        if !samples.isEmpty && !RoomMemoryPage.isCurrent(samples, now: .now) { return "Waiting for a current reading" }
        return RoomMemoryPage.hasLine(samples)
            ? RoomMemoryPage.pressureSentence(RoomMemoryPage.recent(samples)) : words.supporting
    }

    private var swap: String? {
        guard let bytes = insights.memoryReport.flatMap(RoomMonitorPresentation.measuredSwap), bytes > 0 else { return nil }
        return "\(RoomFormat.memory(bytes)) more is kept on disk as swap."
    }

    private func picture(_ report: MemoryReport) -> some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.group) {
            RoomMemoryRooms(parts: RoomMemoryWords.parts(used: report.usedBytes, total: report.totalBytes,
                                                         compressed: report.compressedBytes, wired: report.wiredBytes))
            VStack(alignment: .leading, spacing: RoomTokens.Space.tight) {
                RoomMemoryCurve(samples: insights.memorySamples.samples)
                    .frame(height: RoomTokens.Memory2.curveHeight)
                if let caption = RoomMemoryPage.chartCaption(insights.memorySamples.samples, now: .now) {
                    Text(caption).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
                }
            }
        }
    }

    private var activityMonitor: some View {
        Button("Activity Monitor ›") { insights.openActivityMonitor() }.roomLink(accent)
            .accessibilityLabel("Open Activity Monitor")
    }

    private func list(_ report: MemoryReport) -> some View {
        #if ROOM_APP_STORE
        RoomListPane(title: "Using the most") { activityMonitor } rows: {
            advice(report)
            processes(report.processes)
            notes(report)
        }
        #else
        RoomListPane(title: "Apps") {
            if memoryActions.selectedCount > 0 {
                Button("Untick all") { memoryActions.clearSelection() }.roomLink(accent)
            } else {
                Text("Tick to quit")
            }
        } rows: {
            // Suggestions come before any long list of processes (DESIGN.md).
            advice(report)
            applications
            HStack {
                RoomListPart(title: "In the background")
                Spacer(minLength: 0)
                activityMonitor.font(RoomTokens.Typography.caption.weight(.medium))
            }
            .padding(.top, RoomTokens.Space.group)
            processes(RoomMemoryPage.background(report.processes, apps: Set(memoryActions.applications.map(\.id))))
            notes(report)
        }
        #endif
    }

    @ViewBuilder private func advice(_ report: MemoryReport) -> some View {
        ForEach(RoomMemoryPage.advice(report.recommendations, samples: insights.memorySamples.samples, now: .now)) { recommendation in
            VStack(alignment: .leading, spacing: 3) {
                Text(recommendation.title).font(RoomTokens.Typography.bodyStrong).foregroundStyle(RoomTokens.Ink.graphite)
                Text(recommendation.detail)
                    .font(RoomTokens.Typography.body).foregroundStyle(RoomTokens.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, RoomTokens.Space.row)
            .accessibilityElement(children: .combine)
        }
    }

    private func row<Leading: View>(_ name: String, bytes: Int64?, @ViewBuilder leading: @escaping () -> Leading) -> some View {
        RoomEvidenceRow(name: name, bytes: bytes ?? 0, value: bytes.map(RoomFormat.memory) ?? "Not measured", showsBar: false,
                        icon: leading)
            .padding(.horizontal, RoomTokens.Space.row)
            .contentShape(Rectangle())
    }

    @ViewBuilder private func processes(_ processes: [MemoryProcess]) -> some View {
        ForEach(processes.prefix(RoomMemoryPage.backgroundRows)) { process in
            row(process.name, bytes: process.residentBytes) { RoomProcessIcon(pid: process.id, name: process.name) }
                .padding(.horizontal, -RoomTokens.Space.row)
        }
        if processes.isEmpty { caption("No process sizes were measured.") }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(RoomTokens.Typography.caption).foregroundStyle(RoomTokens.Ink.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, RoomTokens.Space.row)
    }

    @ViewBuilder private func notes(_ report: MemoryReport) -> some View {
        #if ROOM_APP_STORE
        caption("Sizes include shared pages, so they don’t add up.")
        #else
        caption("Sizes include shared pages, so they don’t add up. Apps count their main process only.")
        #endif
        if !report.issues.isEmpty {
            Button(report.issues.count == 1 ? "1 reading failed" : "\(report.issues.count) readings failed") { showingIssues = true }
                .roomLink(accent).font(RoomTokens.Typography.caption)
        }
        if let status = insights.statusMessage { caption(status) }
    }

    #if !ROOM_APP_STORE
    @ViewBuilder private var applications: some View {
        ForEach(memoryActions.applications) { application in
            let selected = memoryActions.selection.contains(application.id)
            Button { memoryActions.toggleSelection(id: application.id) } label: {
                row(application.name, bytes: application.residentBytes) {
                    HStack(spacing: RoomTokens.Space.row) {
                        RoomTick(on: selected)
                        RoomProcessIcon(pid: application.id, name: application.name)
                    }
                }
            }
            .buttonStyle(RoomHoverButtonStyle(cornerRadius: RoomTokens.Radius.row))
            .padding(.horizontal, -RoomTokens.Space.row)
            .disabled(memoryActions.isApplying)
            .accessibilityLabel(RoomMemoryPage.appLabel(application.name, selected: selected, hidden: hide.masksNow))
            .accessibilityValue(RoomMemoryPage.appValue(application.residentBytes, hidden: hide.masksNow))
            .accessibilityAddTraits(selected ? [.isSelected] : [])
        }
        if memoryActions.applications.isEmpty { caption("No apps to quit. System apps and Room stay protected.") }
        if let message = memoryActions.statusMessage { caption(message) }
        if !memoryActions.results.isEmpty { quitResults.padding(.top, RoomTokens.Space.row) }
    }

    private var quitResults: some View {
        VStack(alignment: .leading, spacing: RoomTokens.Space.row) {
            ForEach(memoryActions.results) { result in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: result.status == .closed ? "checkmark.circle" : result.status == .pending ? "clock" : "info.circle")
                        .foregroundStyle(result.status == .closed ? RoomTokens.Status.normal : RoomTokens.Ink.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        RoomMaskable(result.name, kind: .name).font(RoomTokens.Typography.bodyStrong)
                        Text(result.message).font(RoomTokens.Typography.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }
    #endif
}
