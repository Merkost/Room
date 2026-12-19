import Darwin
import Foundation

/// Only the project and tool locations explicitly included for this comparison.
package struct DeveloperBuildScope: Equatable, Sendable {
    package let project: URL
    package let shared: [URL]
    package let derivedData: [URL]

    package init(project: URL, shared: [URL] = [], derivedData: [URL] = []) {
        // Keep remote URLs intact so validation can reject them before opening a path.
        func normalized(_ url: URL) -> URL {
            guard url.isFileURL, url.host?.isEmpty != false || url.host == "localhost" else { return url }
            return url.roomLexicallyNormalized
        }
        self.project = normalized(project)
        self.shared = shared.map(normalized).sorted { $0.path < $1.path }
        self.derivedData = derivedData.map(normalized).sorted { $0.path < $1.path }
    }

    package var roots: [URL] { [project] + shared + derivedData }
}

/// Two user-triggered reads. Never executes tools, saves paths or alters cleanup choices.
package struct DeveloperBuildSnapshot: Sendable {
    package enum Failure: Error { case unavailable, overlapping, changed }
    package struct Change: Identifiable, Sendable {
        package var id: String { url.path }
        package let url: URL
        package let delta: Int64
        package let exists: Bool
    }
    package struct Group: Sendable {
        package let delta: Int64?
        package let changes: [Change]
    }
    package struct Comparison: Sendable {
        package let project: Group
        package let shared: Group
    }

    private struct Root: Equatable, Sendable {
        let identity: DiskRootIdentity
        let device: UInt64
        let volume: String
    }

    private struct Readings: Sendable {
        var bytes: [String: Int64] = [:]
        var unverified: Set<String> = []
        var partial = false

        func changes(to other: Self) -> Group {
            let incomplete = Group(delta: nil, changes: [])
            guard !partial, !other.partial, unverified.isDisjoint(with: other.bytes.keys),
                  other.unverified.isDisjoint(with: bytes.keys) else { return incomplete }
            var changes: [Change] = []
            var total: Int128 = 0
            for path in Set(bytes.keys).union(other.bytes.keys) {
                let delta = (other.bytes[path] ?? 0) - (bytes[path] ?? 0)
                guard delta != 0 else { continue }
                total += Int128(delta)
                changes.append(Change(url: URL(fileURLWithPath: path, isDirectory: true),
                                      delta: delta, exists: other.bytes[path] != nil))
            }
            changes.sort { abs($0.delta) == abs($1.delta) ? $0.id < $1.id : abs($0.delta) > abs($1.delta) }
            return Group(delta: Int64(exactly: total), changes: changes)
        }
    }

    package let scope: DeveloperBuildScope
    package let measuredAt: Date
    private let roots: [Root]
    private let project: Readings
    private let shared: Readings

    package var projectComplete: Bool { !project.partial }
    package var sharedComplete: Bool { !shared.partial }

    package func compared(with later: Self) -> Comparison? {
        guard scope == later.scope, roots == later.roots, measuredAt <= later.measuredAt else { return nil }
        return Comparison(project: project.changes(to: later.project), shared: shared.changes(to: later.shared))
    }

    package static func capture(_ scope: DeveloperBuildScope, matching baseline: Self? = nil,
                                limits: DeveloperProjectScanner.Limits = .init()) async throws -> Self {
        try Task.checkCancellation()
        if let baseline, baseline.scope != scope { throw Failure.changed }
        let expected = baseline?.roots
        let result = await DeveloperProjectScanner.offPool { stop in
            Result {
                try withoutDatalessMaterialization { try read(scope, expected: expected, limits: limits, stop: stop) }
            }
        }
        try Task.checkCancellation()
        return try result.get()
    }

    private static func read(_ scope: DeveloperBuildScope, expected: [Root]?, limits: DeveloperProjectScanner.Limits,
                             stop: DeveloperProjectScanner.StopFlag) throws -> Self {
        guard scope.roots.count <= 65 else { throw Failure.unavailable }
        let paths = scope.roots.map { RoomProtectionPath($0.path) }
        for (index, path) in paths.enumerated() where paths.prefix(index).contains(where: { path.overlaps($0) }) {
            throw Failure.overlapping
        }
        let roots = try scope.roots.map(root)
        if let expected, expected != roots { throw Failure.changed }
        let search = DeveloperProjectScanner.search(home: scope.project, excluding: [], limits: limits,
                                                    stop: stop, focusedProject: true)
        guard let found = search.found.first, found.url.path == scope.project.path else { throw Failure.unavailable }
        var project = Readings(unverified: found.unverified, partial: search.partial || !found.fullyRead)
        var shared = Readings()
        let deadline = Date().addingTimeInterval(limits.measureTime)
        func measure(_ url: URL, on owner: Root, into group: inout Readings) {
            guard !stop.isStopped, Date() < deadline, let before = directory(url), before.device == owner.device
            else { group.partial = true; return }
            let size = DeveloperProjectScanner.measure(url, maximumEntries: limits.maximumEntriesPerFolder,
                                                      deadline: deadline, stop: stop)
            guard !size.partial, size.scannedDevice == owner.device, size.bytes >= 0, directory(url) == before
            else { group.partial = true; return }
            group.bytes[url.path] = size.bytes
        }

        // The same project can contain several build systems. Count only outermost outputs.
        let folders = found.folders.sorted { $0.url.path < $1.url.path }
        var included: Set<String> = []
        for folder in folders {
            guard !stop.isStopped else { throw CancellationError() }
            var parent = folder.url.deletingLastPathComponent()
            while parent.path != scope.project.path && parent.path != "/" && !included.contains(parent.path) {
                parent.deleteLastPathComponent()
            }
            guard parent.path == scope.project.path, included.insert(folder.url.path).inserted else { continue }
            measure(folder.url, on: roots[0], into: &project)
        }
        for (folder, owner) in zip(scope.shared, roots.dropFirst()) {
            measure(folder, on: owner, into: &shared)
        }
        for (location, owner) in zip(scope.derivedData, roots.suffix(scope.derivedData.count)) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: location.path),
                  names.count <= limits.maximumDirectories else {
                project.partial = true
                shared.partial = true
                continue
            }
            for name in names {
                guard !stop.isStopped else { throw CancellationError() }
                guard Date() < deadline else { project.partial = true; shared.partial = true; break }
                let folder = location.appendingPathComponent(name, isDirectory: true)
                if ["ModuleCache.noindex", "SDKStatCaches.noindex", "CompilationCache.noindex"].contains(name) {
                    measure(folder, on: owner, into: &shared)
                } else if let workspace = DeveloperResourcesEngine.buildWorkspace(in: folder),
                          workspace.roomWithoutSystemAliases.path.hasPrefix(scope.project.roomWithoutSystemAliases.path + "/"),
                          directory(workspace) != nil {
                    measure(folder, on: owner, into: &project)
                } else {
                    // A missing or changed info.plist is not proof of a deletion.
                    project.unverified.insert(folder.path)
                }
            }
        }
        guard !stop.isStopped else { throw CancellationError() }
        guard try scope.roots.map(root) == roots else { throw Failure.changed }
        return Self(scope: scope, measuredAt: Date(), roots: roots, project: project, shared: shared)
    }

    private static func root(_ url: URL) throws -> Root {
        guard let info = status(url),
              let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.volumeUUIDStringKey, .volumeIsLocalKey]),
              values.volumeIsLocal == true, let volume = values.volumeUUIDString, !volume.isEmpty else { throw Failure.unavailable }
        return Root(identity: DiskRootIdentity(info), device: FileIdentity(info).device, volume: volume)
    }

    private static func directory(_ url: URL) -> FileIdentity? { status(url).map(FileIdentity.init) }

    private static func status(_ url: URL) -> stat? {
        guard url.isFileURL, url.host?.isEmpty != false || url.host == "localhost" else { return nil }
        let descriptor = open(url.roomWithoutSystemAliases.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == getuid(),
              info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
        return info
    }
}
