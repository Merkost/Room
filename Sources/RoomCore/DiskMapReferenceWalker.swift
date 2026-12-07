import Darwin
import Foundation

package struct DiskMapReferenceWalker {
    let inputURL: URL
    let root: URL
    let progressInterval: TimeInterval
    let progress: (@Sendable (DiskScanProgress) -> Void)?
    private(set) var volumeID: String?
    private var children: [DiskMapItem] = []
    private var largest = LargestDiskFiles()
    private var measured = DiskTotals()
    private var issues = DiskScanIssues()
    private var seenHardLinks: Set<DiskInode> = []
    private var seenDirectories: Set<DiskInode> = []
    private var cancelled = false
    private var lastProgress = Date.distantPast
    private var currentName: String
    private let treePolicy: DiskScanPolicy?
    private var treeBuilder: RoomTreeBuilder?
    private var topLevelTotal: Int?
    private var currentTopLevel: String?
    private var completedTopLevel: [DiskTopLevelRoom] = []

    private var partialEventCount: Int { issues.partialEventCount }

    init(url: URL, progressInterval: TimeInterval, progress: (@Sendable (DiskScanProgress) -> Void)?,
         treePolicy: DiskScanPolicy? = nil) {
        inputURL = url
        root = url.isFileURL ? url.roomLexicallyNormalized : url
        currentName = url.lastPathComponent
        self.progressInterval = progressInterval
        self.progress = progress
        self.treePolicy = treePolicy
        if treePolicy != nil { treeBuilder = RoomTreeBuilder(rootName: url.lastPathComponent) }
    }

    mutating func finishTree(partial: Bool) -> RoomTreeNode {
        guard var builder = treeBuilder else { preconditionFailure("A retained scan must supply a tree builder.") }
        return builder.finish(partial: partial)
    }

    mutating func run() -> DiskMapReport {
        publishProgress(force: true)
        if Task.isCancelled {
            cancelled = true
        } else if !inputURL.isFileURL || inputURL.path.isEmpty ||
                    (inputURL.host != nil && inputURL.host != "" && inputURL.host != "localhost") {
            recordIssue(root, "Choose a local folder to inspect.")
        } else {
            do {
                try withoutDatalessMaterialization {
                    let directory = DiskOpenDirectory(try openDiskRoot(root))
                    guard let metadata = directory.metadata() else {
                        throw DiskMapFailure("The selected folder could not be inspected: \(systemMessage(errno)).")
                    }
                    if treePolicy != nil { volumeID = directory.volumeUUID() }
                    seenDirectories.insert(metadata.inode)
                    walk(directory, expected: metadata)
                    if !Task.isCancelled { checkRootAfterScan(root, expected: metadata, issues: &issues) }
                }
            } catch { recordIssue(root, error.localizedDescription) }
        }
        cancelled = cancelled || Task.isCancelled
        publishProgress(force: true)
        cancelled = cancelled || Task.isCancelled
        return diskReport(root: root, children: children, largest: largest, measured: measured,
                          issues: issues, cancelled: cancelled)
    }

    private struct Frame {
        let directory: DiskOpenDirectory
        let expected: DiskMetadata
        let url: URL
        let hidden: Bool
        let partialBefore: Int
        let filter: DiskScanPolicy.DirectoryFilter?
        var names: [String] = []
        var index = 0
        var totals = DiskTotals()
    }

    private enum Inspection {
        case item(DiskMapItem, DiskTotals)
        case directory(DiskOpenDirectory, DiskMetadata, hidden: Bool)
    }

    private mutating func frame(_ directory: DiskOpenDirectory, expected: DiskMetadata, url: URL, hidden: Bool) -> Frame {
        let filter = treePolicy?.filter(in: url.path, name: url.lastPathComponent)
        var frame = Frame(directory: directory, expected: expected, url: url,
                          hidden: hidden, partialBefore: partialEventCount, filter: filter)
        let descriptor = dup(directory.descriptor)
        guard descriptor >= 0 else {
            recordIssue(url, DiskDirectoryReader.cannotRead(errno))
            return frame
        }
        guard let stream = fdopendir(descriptor) else {
            let code = errno
            close(descriptor)
            recordIssue(url, DiskDirectoryReader.cannotRead(code))
            return frame
        }
        defer { closedir(stream) }
        var entries: [(name: String, directory: Bool)] = []
        let error = DiskDirectoryReader.forEachName(in: stream) { name, type in
            guard let name else {
                recordIssue(url, "A filename could not be decoded safely and was skipped.")
                return
            }
            var directoryEntry = type == DT_DIR
            if type == DT_UNKNOWN, filter?.skipReason(for: name) == nil {
                if case let .measured(metadata) = DiskDirectoryReader.statEntry(directory.descriptor, name: name) {
                    directoryEntry = metadata.isDirectory
                }
            }
            entries.append((name, directoryEntry))
        }
        if error != 0 { recordIssue(url, DiskDirectoryReader.incompleteRead(error)) }
        frame.names = entries.sorted {
            DiskDirectoryEntry.order($0.name, $1.name, lhsDirectory: $0.directory, rhsDirectory: $1.directory)
        }.map(\.name)
        return frame
    }

    // The reference still resolves and aggregates one entry at a time. Explicit frames keep
    // the depth limit independent of the cooperative thread's native stack size.
    private mutating func walk(_ directory: DiskOpenDirectory, expected: DiskMetadata) {
        var stack = [frame(directory, expected: expected, url: root,
                           hidden: StorageClassification.isHiddenPath(root) || expected.isHidden)]
        if treePolicy != nil, progress != nil, !Task.isCancelled { topLevelTotal = stack[0].names.count }
        while let current = stack.indices.last {
            if Task.isCancelled { cancelled = true }
            if cancelled || stack[current].index == stack[current].names.count {
                let finished = stack.removeLast()
                if !cancelled, finished.directory.metadata()?.directoryIdentity != finished.expected.directoryIdentity {
                    recordIssue(finished.url, diskDirectoryChanged)
                }
                if current > 0 {
                    let partial = cancelled || partialEventCount != finished.partialBefore
                    treeBuilder?.leaveDirectory(partial: partial)
                    if current == 1 {
                        children.append(item(finished.url, isDirectory: true, totals: finished.totals,
                            isHidden: finished.hidden, modifiedAt: finished.expected.modifiedAt))
                        completeTopLevel(finished.url.lastPathComponent, totals: finished.totals,
                                         partialBefore: finished.partialBefore)
                    }
                    stack[current - 1].totals.add(finished.totals)
                }
                continue
            }
            currentName = stack[current].url.lastPathComponent
            publishProgress()
            if Task.isCancelled { continue }
            let name = stack[current].names[stack[current].index]
            stack[current].index += 1
            let url = stack[current].url.appendingPathComponent(name, isDirectory: false)
            if current == 0 { currentTopLevel = name }
            let partialBefore = partialEventCount
            switch scanItem(parent: stack[current].directory, name: name, url: url, depth: current + 1,
                            inheritedHidden: stack[current].hidden, filter: stack[current].filter) {
            case let .item(item, totals):
                stack[current].totals.add(totals)
                if current == 0 {
                    children.append(item)
                    completeTopLevel(name, totals: totals, partialBefore: partialBefore)
                }
            case let .directory(child, metadata, hidden):
                treeBuilder?.enterDirectory(name)
                stack.append(frame(child, expected: metadata, url: url, hidden: hidden))
            }
        }
        currentTopLevel = nil
    }

    private mutating func completeTopLevel(_ name: String, totals: DiskTotals, partialBefore: Int) {
        guard !Task.isCancelled, treePolicy != nil, progress != nil else { return }
        completedTopLevel.append(DiskTopLevelRoom(name: name, bytes: totals.allocatedBytes,
            files: totals.fileCount, kindBytes: totals.stringKinds, isPartial: partialEventCount != partialBefore))
    }

    private mutating func scanItem(parent: DiskOpenDirectory, name: String, url: URL, depth: Int, inheritedHidden: Bool,
                                   filter: DiskScanPolicy.DirectoryFilter?) -> Inspection {
        // Even a metadata lookup can trigger a macOS privacy prompt.
        if let reason = filter?.skipReason(for: name) {
            recordIssue(url, reason)
            treeBuilder?.skip(name, isDirectory: true)
            return .item(item(url, isDirectory: true, totals: DiskTotals()), DiskTotals())
        }
        let metadata: DiskMetadata
        switch DiskDirectoryReader.statEntry(parent.descriptor, name: name) {
        case let .measured(value): metadata = value
        case let .unreadable(code):
            recordIssue(url, "This item could not be inspected: \(systemMessage(code)).")
            treeBuilder?.skip(name, isDirectory: false)
            return .item(item(url, isDirectory: false, totals: DiskTotals()), DiskTotals())
        case .skipped: preconditionFailure("A POSIX metadata lookup cannot return a policy exclusion.")
        }
        let hidden = inheritedHidden || name.hasPrefix(".") || metadata.isHidden
        currentName = name
        if metadata.isSymbolicLink {
            issues.symbolicLinks += 1
            treeBuilder?.skip(name, isDirectory: false)
            return .item(item(url, isDirectory: false, totals: DiskTotals()), DiskTotals())
        }
        if metadata.isRegular {
            var attributedBytes = metadata.allocatedBytes
            var isFirstAllocation = true
            if metadata.linkCount > 1 {
                issues.sawSharedAllocation = true
                isFirstAllocation = seenHardLinks.insert(metadata.inode).inserted
                if !isFirstAllocation { attributedBytes = 0 }
            }
            let category = StorageClassification.category(for: url)
            let totals = DiskTotals.file(allocatedBytes: attributedBytes, logicalBytes: metadata.logicalBytes,
                category: category, isHidden: hidden)
            measured.add(totals)
            treeBuilder?.file(name, bytes: attributedBytes, kind: StorageKind.kind(category: category, isHidden: hidden)?.rawValue)
            let result = item(url, isDirectory: false, totals: totals, isHidden: hidden, modifiedAt: metadata.modifiedAt)
            if isFirstAllocation { largest.offer(result) }
            publishProgress()
            return .item(result, totals)
        }
        guard metadata.isDirectory else {
            issues.specialItems += 1
            treeBuilder?.skip(name, isDirectory: false)
            return .item(item(url, isDirectory: false, totals: DiskTotals()), DiskTotals())
        }
        guard depth < 128 else {
            recordIssue(url, diskDepthLimitIssue)
            treeBuilder?.skip(name, isDirectory: true)
            return .item(item(url, isDirectory: true, totals: DiskTotals()), DiskTotals())
        }
        guard seenDirectories.insert(metadata.inode).inserted else {
            issues.repeatedDirectories += 1
            treeBuilder?.skip(name, isDirectory: true)
            return .item(item(url, isDirectory: true, totals: DiskTotals()), DiskTotals())
        }
        do {
            return .directory(try parent.openChild(name, expected: metadata), metadata, hidden: hidden)
        } catch {
            recordIssue(url, error.localizedDescription)
            treeBuilder?.skip(name, isDirectory: true)
            return .item(item(url, isDirectory: true, totals: DiskTotals()), DiskTotals())
        }
    }

    private func item(_ url: URL, isDirectory: Bool, totals: DiskTotals, isHidden: Bool? = nil, modifiedAt: Date? = nil) -> DiskMapItem {
        diskItem(url: url, isDirectory: isDirectory, totals: totals, hidden: isHidden, modifiedAt: modifiedAt)
    }

    private mutating func recordIssue(_ url: URL, _ message: String) {
        issues.record(url, message)
    }

    private mutating func publishProgress(force: Bool = false) {
        guard let progress else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastProgress) >= progressInterval else { return }
        lastProgress = now
        progress(DiskScanProgress(visitedFiles: measured.fileCount, allocatedBytes: measured.allocatedBytes,
            currentName: currentName, topLevelTotal: topLevelTotal, currentTopLevel: currentTopLevel,
            completedTopLevel: completedTopLevel))
        completedTopLevel.removeAll(keepingCapacity: true)
    }
}
