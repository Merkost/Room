import AppKit
import Darwin
import Foundation
import Observation
import RoomCore

nonisolated enum RoomInsightDestination: Hashable, Sendable {
    case overview, clean, memory, disk
    case reviewCaches(RoomCleanupReview.MenuTarget)
}

nonisolated struct RoomAccessFolder: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let url: URL
}

nonisolated struct RoomUnavailableAccessFolder: Identifiable, Equatable, Sendable {
    let id: String
    let url: URL?
    var name: String { url?.lastPathComponent ?? String(localized: "Unavailable folder") }
}

nonisolated struct RoomBookmarkResolution: Sendable {
    let url: URL
    let isStale: Bool
}

/// Stores only read bookmarks of folders a person approved or Room can read with Full Disk Access.
@Observable @MainActor
final class RoomFileAccess {
    static let shared = RoomFileAccess()

    fileprivate nonisolated struct DirectoryIdentity: Codable, Equatable, Sendable {
        let device: Int32
        let inode: UInt64
        let birthSeconds: Int
        let birthNanoseconds: Int

        static func read(_ url: URL) -> Self? {
            var info = stat()
            guard url.isFileURL, lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
            return Self(device: info.st_dev, inode: info.st_ino,
                        birthSeconds: info.st_birthtimespec.tv_sec, birthNanoseconds: info.st_birthtimespec.tv_nsec)
        }
    }

    fileprivate nonisolated struct Record: Codable, Sendable {
        let id: String
        var bookmark: Data
        var lastKnownPath: String?
        var identity: DirectoryIdentity?
    }

    fileprivate nonisolated struct ReadApprovals: Sendable {
        var records: [Record]
        var resolved: [RoomAccessFolder] = []
        var unavailable: [RoomUnavailableAccessFolder] = []
        var pathsChanged = false
    }

    nonisolated struct DropBookmark: Sendable {
        let url: URL
        fileprivate let data: Data
        fileprivate let identity: DirectoryIdentity
        fileprivate let savedRecords: Data?
        fileprivate let approvals: ReadApprovals
    }

    private let defaults: UserDefaults
    private let key = "RoomApprovedFolderBookmarks"
    private var records: [Record]
    private var resolvedFolders: [RoomAccessFolder] = []
    private var stagedRemovalIDs: Set<String> = []
    var folders: [RoomAccessFolder] { resolvedFolders.filter { !stagedRemovalIDs.contains($0.id) } }
    private var unresolvedFolders: [RoomUnavailableAccessFolder] = []
    var unavailableFolders: [RoomUnavailableAccessFolder] {
        unresolvedFolders.filter { !stagedRemovalIDs.contains($0.id) }
    }
    private(set) var note: String?
    @ObservationIgnored private let bookmarkResolver: (Data) throws -> RoomBookmarkResolution
    @ObservationIgnored private let bookmarkCreator: (URL) throws -> Data
    @ObservationIgnored private let usesNativeBookmarks: Bool

    init(defaults: UserDefaults = .standard,
         bookmarkResolver: ((Data) throws -> RoomBookmarkResolution)? = nil,
         bookmarkCreator: ((URL) throws -> Data)? = nil) {
        self.defaults = defaults
        self.bookmarkResolver = bookmarkResolver ?? Self.resolveBookmark
        self.bookmarkCreator = bookmarkCreator ?? Self.createBookmark
        usesNativeBookmarks = bookmarkResolver == nil && bookmarkCreator == nil
        records = Self.decodeRecords(defaults.data(forKey: key))
        resolveBookmarks()
    }

    func remember(_ url: URL) throws -> URL {
        reloadRecords()
        let (bookmark, resolvedURL, identity) = try approvedBookmark(for: url)
        let existing = folders.first { Self.lexicalPath($0.url) == Self.lexicalPath(resolvedURL) }
        let index = existing.flatMap { folder in records.firstIndex { $0.id == folder.id } }
        let recordID = saveBookmark(bookmark, url: resolvedURL, identity: identity, replacing: index)
        guard let approved = folders.first(where: { $0.id == recordID }) else { throw CocoaError(.fileReadUnknown) }
        // Bookmark resolution may canonicalize /var to /private/var. Scan the
        // approved resolved URL instead of re-prompting on that alias mismatch.
        return approved.url
    }

    func prepareDropBookmark(for url: URL) async throws -> DropBookmark {
        let savedRecords = defaults.data(forKey: key)
        if usesNativeBookmarks { return try await Self.prepareNativeDropBookmark(for: url, savedRecords: savedRecords) }
        return try Self.makeDropBookmark(for: url, savedRecords: savedRecords,
                                        create: bookmarkCreator, resolve: bookmarkResolver)
    }

    @concurrent private static func prepareNativeDropBookmark(for url: URL, savedRecords: Data?) async throws -> DropBookmark {
        try makeDropBookmark(for: url, savedRecords: savedRecords, create: createBookmark, resolve: resolveBookmark)
    }

    private nonisolated static func makeDropBookmark(for url: URL, savedRecords: Data?, create: (URL) throws -> Data,
                                                     resolve: (Data) throws -> RoomBookmarkResolution) throws -> DropBookmark {
        try Task.checkCancellation()
        return try withoutDatalessMaterialization {
            guard let identity = DirectoryIdentity.read(url) else { throw CocoaError(.fileReadUnknown) }
            let data = try create(url)
            let resolved = try resolve(data)
            guard !resolved.isStale, DirectoryIdentity.read(resolved.url) == identity else {
                throw CocoaError(.fileReadUnknown)
            }
            let approvals = resolveBookmarks(decodeRecords(savedRecords), using: resolve)
            try Task.checkCancellation()
            return DropBookmark(url: resolved.url, data: data, identity: identity,
                                savedRecords: savedRecords, approvals: approvals)
        }
    }

    func rememberDropBookmark(_ drop: DropBookmark) throws(RoomFolderDrop.Refusal) {
        guard defaults.data(forKey: key) == drop.savedRecords else { throw .busy }
        var approvals = drop.approvals
        let path = Self.lexicalPath(drop.url)
        let matches = approvals.records.indices.filter { index in
            let record = approvals.records[index]
            return record.identity == drop.identity || record.lastKnownPath == path ||
                approvals.unavailable.contains { $0.id == record.id && $0.url.map(Self.lexicalPath) == path }
        }
        func renewalRequired() -> RoomFolderDrop.Refusal {
            apply(approvals)
            return .renewAccess
        }
        guard matches.count <= 1 else { throw renewalRequired() }
        let id: String
        if let index = matches.first {
            let record = approvals.records[index]
            let hasLiveBookmark = approvals.resolved.contains { $0.id == record.id }
            guard !stagedRemovalIDs.contains(record.id),
                  record.identity == drop.identity || (record.identity == nil && hasLiveBookmark) else {
                throw renewalRequired()
            }
            id = record.id
            approvals.records[index] = Record(id: id, bookmark: drop.data, lastKnownPath: drop.url.path, identity: drop.identity)
        } else {
            id = UUID().uuidString
            approvals.records.append(Record(id: id, bookmark: drop.data, lastKnownPath: drop.url.path, identity: drop.identity))
        }
        let folder = Self.accessFolder(id: id, url: drop.url)
        approvals.unavailable.removeAll { $0.id == id }
        if let index = approvals.resolved.firstIndex(where: { $0.id == id }) {
            approvals.resolved[index] = folder
        } else {
            approvals.resolved.append(folder)
        }
        apply(approvals)
        persist()
    }

    /// Restore the same root so a retained tree, saved view, or Room keeps its identity.
    func renew(id: String, approvedURL: URL) throws {
        reloadRecords()
        guard let folder = unavailableFolders.first(where: { $0.id == id }),
              let expected = folder.url, let index = records.firstIndex(where: { $0.id == id }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let (bookmark, approved, identity) = try approvedBookmark(for: approvedURL)
        guard Self.lexicalPath(approved) == Self.lexicalPath(expected),
              !folders.contains(where: { Self.lexicalPath($0.url) == Self.lexicalPath(approved) }) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        saveBookmark(bookmark, url: approved, identity: identity, replacing: index)
        guard folders.contains(where: { $0.id == id }) else { throw CocoaError(.fileReadUnknown) }
    }

    func stageRemoval(id: String) { stagedRemovalIDs.insert(id) }

    func undoRemoval(id: String) { stagedRemovalIDs.remove(id) }

    func forget(id: String) {
        reloadRecords()
        records.removeAll { $0.id == id }
        stagedRemovalIDs.remove(id)
        persist()
        resolveBookmarks()
    }

    func scope(for url: URL) -> URL? {
        approval(for: url)?.url
    }

    func approval(for url: URL) -> RoomAccessFolder? {
        folders.filter { Self.contains(parent: $0.url, child: url) }
            .max { $0.url.path.count < $1.url.path.count }
    }

    func setNote(_ message: String?) { note = message }

    private func reloadRecords() {
        records = Self.decodeRecords(defaults.data(forKey: key))
        resolveBookmarks()
    }

    private nonisolated static func decodeRecords(_ data: Data?) -> [Record] {
        data.flatMap { try? JSONDecoder().decode([Record].self, from: $0) } ?? []
    }

    nonisolated static func contains(parent: URL, child: URL) -> Bool {
        guard parent.isFileURL, child.isFileURL else { return false }
        let root = lexicalPath(parent)
        let path = lexicalPath(child)
        return path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }

    nonisolated static func lexicalPath(_ url: URL) -> String {
        var components: [String] = []
        for part in url.pathComponents where part != "/" && part != "." {
            if part == ".." { if !components.isEmpty { components.removeLast() } }
            else { components.append(part) }
        }
        return "/" + components.joined(separator: "/")
    }

    private func resolveBookmarks() {
        let approvals = Self.resolveBookmarks(records, using: bookmarkResolver)
        apply(approvals)
        if approvals.pathsChanged { persist() }
    }

    private nonisolated static func resolveBookmarks(_ records: [Record], using resolve: (Data) throws -> RoomBookmarkResolution)
        -> ReadApprovals {
        var approvals = ReadApprovals(records: records)
        for index in records.indices {
            let record = records[index]
            let known = record.lastKnownPath.map { URL(filePath: $0, directoryHint: .isDirectory) }
            do {
                let bookmark = try resolve(record.bookmark)
                if bookmark.isStale {
                    approvals.unavailable.append(.init(id: record.id, url: known ?? bookmark.url))
                } else {
                    let url = bookmark.url
                    approvals.resolved.append(accessFolder(id: record.id, url: url))
                    if record.lastKnownPath != url.path {
                        approvals.records[index].lastKnownPath = url.path
                        approvals.pathsChanged = true
                    }
                }
            } catch {
                approvals.unavailable.append(.init(id: record.id, url: known))
            }
        }
        return approvals
    }

    private nonisolated static func accessFolder(id: String, url: URL) -> RoomAccessFolder {
        RoomAccessFolder(id: id, name: url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent, url: url)
    }

    private func apply(_ approvals: ReadApprovals) {
        records = approvals.records
        resolvedFolders = approvals.resolved
        unresolvedFolders = approvals.unavailable
        note = approvals.unavailable.isEmpty ? nil : String(localized: "Renew or remove unavailable folders in Settings.")
    }

    private func approvedBookmark(for url: URL) throws -> (Data, URL, DirectoryIdentity?) {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let scope = url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        let identity = DirectoryIdentity.read(url)
        let bookmark = try bookmarkCreator(url)
        let resolution = try bookmarkResolver(bookmark)
        guard !resolution.isStale, resolution.url.isFileURL else { throw CocoaError(.fileReadUnknown) }
        return (bookmark, resolution.url, identity == DirectoryIdentity.read(resolution.url) ? identity : nil)
    }

    private nonisolated static func createBookmark(_ url: URL) throws -> Data {
        try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private nonisolated static func resolveBookmark(_ data: Data) throws -> RoomBookmarkResolution {
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
            relativeTo: nil, bookmarkDataIsStale: &stale)
        return RoomBookmarkResolution(url: url, isStale: stale)
    }

    @discardableResult
    private func saveBookmark(_ bookmark: Data, url: URL, identity: DirectoryIdentity?, replacing index: Int?) -> String {
        let record = Record(id: index.map { records[$0].id } ?? UUID().uuidString, bookmark: bookmark,
                            lastKnownPath: url.path, identity: identity)
        if let index { records[index] = record } else { records.append(record) }
        persist()
        resolveBookmarks()
        return record.id
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        defaults.set(data, forKey: key)
    }
}
