import Foundation
import Observation
import RoomCore

/// Retained by Developer so the user can dismiss Details while a build runs.
@Observable @MainActor
final class RoomBuildMeasurement {
    struct Tool: Identifiable {
        let url: URL
        let title: String
        let xcode: Bool
        var id: String { url.path }
    }

    private(set) var baseline: DeveloperBuildSnapshot?
    private(set) var comparison: DeveloperBuildSnapshot.Comparison?
    private(set) var problem: String?
    private var task: Task<Void, Never>?
    private var grants: [RoomAccessFolder] = []
    private var token = UUID()
    /// Where Build readiness learns; the model's own defaults, so tests stay apart.
    let needs: RoomBuildNeedStore

    init(needs: RoomBuildNeedStore = .shared) {
        self.needs = needs
    }

    var busy: Bool { task != nil }
    var active: Bool { busy || baseline != nil || problem != nil }

    static func total(_ group: DeveloperBuildSnapshot.Group) -> String? {
        guard let delta = group.delta else { return nil }
        if delta == 0 { return group.changes.isEmpty ? "No change" : "No net change" }
        return signed(delta)
    }

    static func signed(_ amount: Int64) -> String {
        (amount > 0 ? "+" : "−") + RoomFormat.gb(Int64(clamping: amount.magnitude))
    }

    func reset() {
        token = UUID()
        task?.cancel()
        task = nil
        grants = []
        baseline = nil
        comparison = nil
        problem = nil
    }

    func checkAccess(_ current: [RoomAccessFolder]) {
        if !grants.allSatisfy(current.contains) { reset() }
    }

    func unavailable() {
        reset()
        problem = "Folders changed. Scan Developer again."
    }

    func capture(_ scope: DeveloperBuildScope, approvals: [RoomAccessFolder],
                 stillAllowed: @escaping () -> Bool) {
        guard !busy else { return }
        if baseline != nil && grants != approvals { unavailable(); return }
        problem = nil
        comparison = nil
        grants = approvals
        let key = UUID()
        token = key
        task = Task { [weak self] in
            let opened = approvals.filter { $0.url.startAccessingSecurityScopedResource() }
            defer { for grant in opened { grant.url.stopAccessingSecurityScopedResource() } }
            guard !Task.isCancelled, self?.token == key else { return }
            guard stillAllowed() else { self?.unavailable(); return }
            do {
                let reading = try await DeveloperBuildSnapshot.capture(scope, matching: self?.baseline)
                guard let self, !Task.isCancelled, self.token == key else { return }
                self.task = nil
                guard stillAllowed() else { self.unavailable(); return }
                if let baseline = self.baseline {
                    guard let changes = baseline.compared(with: reading) else { self.unavailable(); return }
                    self.comparison = changes
                    if let need = RoomBuildReadiness.need(from: changes) {
                        self.needs.record(project: baseline.scope.project, bytes: need)
                    }
                } else if reading.projectComplete {
                    self.baseline = reading
                } else {
                    self.problem = "Project scan incomplete. Try again when the project is idle."
                }
            } catch DeveloperBuildSnapshot.Failure.changed {
                if self?.token == key { self?.unavailable() }
            } catch {
                guard let self, !Task.isCancelled, self.token == key else { return }
                self.task = nil
                self.problem = "Couldn’t measure these folders. Check access and try again."
            }
        }
    }
}

extension RoomDeveloperModel {
    var buildProjects: [URL] {
        var projects = (projectScan?.projects ?? []).map(\.url)
        projects += (report?.projects ?? []).map { URL(fileURLWithPath: $0.root, isDirectory: true) }
        var seen: Set<String> = []
        return projects.filter { seen.insert($0.path).inserted }.sorted {
            let name = $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
            return name == .orderedSame ? $0.path < $1.path : name == .orderedAscending
        }
    }

    var buildTools: [RoomBuildMeasurement.Tool] {
        var seen: Set<String> = []
        return locations.compactMap { location in
            let root = location.folder.url.standardizedFileURL
            let url: URL
            let title: String
            switch location.role {
            case .gradle:
                url = root.lastPathComponent == "caches" ? root : root.appendingPathComponent("caches", isDirectory: true)
                title = "Gradle caches"
            case .xcode:
                url = root
                title = "Xcode DerivedData"
            case .konan:
                url = root
                title = "Kotlin/Native"
            default: return nil
            }
            guard seen.insert(url.path).inserted else { return nil }
            return RoomBuildMeasurement.Tool(url: url, title: title, xcode: location.role == .xcode)
        }
    }

    func measureBuild(project: URL, tools: Set<URL>) {
        guard !buildMeasurement.busy, buildMeasurement.baseline == nil else { return }
        let paths = Set(tools.map { $0.standardizedFileURL.path })
        let selected = buildTools.filter { paths.contains($0.url.path) }
        guard selected.count == tools.count else { buildMeasurement.unavailable(); return }
        let scope = DeveloperBuildScope(project: project, shared: selected.filter { !$0.xcode }.map(\.url),
                                        derivedData: selected.filter(\.xcode).map(\.url))
        readBuild(scope)
    }

    func compareBuild() {
        guard !buildMeasurement.busy, let scope = buildMeasurement.baseline?.scope else { return }
        readBuild(scope)
    }

    private func readBuild(_ scope: DeveloperBuildScope) {
        guard let approvals = buildApprovals(for: scope) else { buildMeasurement.unavailable(); return }
        buildMeasurement.capture(scope, approvals: approvals) { [weak self] in
            self?.buildApprovals(for: scope) == approvals
        }
    }
}
