import Foundation

struct DiskMapTraversal {
    let inputURL: URL
    let root: URL
    let policy: DiskScanPolicy?
    let progressInterval: TimeInterval
    let progress: (@Sendable (DiskScanProgress) -> Void)?

    private(set) var volumeID: String?
    private var tree: RoomTreeBuilder?
    private var children: [DiskMapItem] = []
    private var largest = LargestDiskFiles()
    private var issues = DiskScanIssues()
    private var seenHardLinks: Set<DiskInode> = []
    private var seenDirectories: Set<DiskInode> = []
    private var visitedFiles = 0
    private var allocatedBytes: Int64 = 0
    private var currentName: String
    private var currentTopLevel: String?
    private var topLevelTotal: Int?
    private var completedTopLevel: [DiskTopLevelRoom] = []
    private var lastProgress = Date.distantPast

    init(url: URL, policy: DiskScanPolicy?, progressInterval: TimeInterval, progress: (@Sendable (DiskScanProgress) -> Void)?) {
        inputURL = url
        root = url.isFileURL ? url.roomLexicallyNormalized : url
        self.policy = policy
        self.progressInterval = progressInterval
        self.progress = progress
        currentName = url.lastPathComponent
        if policy != nil { tree = RoomTreeBuilder(rootName: url.lastPathComponent) }
    }

    mutating func run() async -> DiskMapReport {
        publishProgress(force: true)
        var totals = DiskTotals()
        if !Task.isCancelled {
            if !inputURL.isFileURL || inputURL.path.isEmpty ||
                (inputURL.host != nil && inputURL.host != "" && inputURL.host != "localhost") {
                issues.record(root, "Choose a local folder to inspect.")
            } else {
                do {
                    let opened = try withoutDatalessMaterialization {
                        let directory = DiskOpenDirectory(try openDiskRoot(root))
                        guard let metadata = directory.metadata() else {
                            throw DiskMapFailure("The selected folder could not be inspected: \(systemMessage(errno)).")
                        }
                        if policy != nil { volumeID = directory.volumeUUID() }
                        let filter = policy?.filter(in: root.path, name: root.lastPathComponent)
                        let listing = DiskDirectoryReader(policy: filter).read(directory)
                        return ReadDirectory(directory: directory, listing: listing, expected: metadata)
                    }
                    seenDirectories.insert(opened.expected.inode)
                    if tree != nil, progress != nil, opened.listing.readIssue == nil, !Task.isCancelled {
                        topLevelTotal = opened.listing.entries.count + opened.listing.invalidNames
                    }
                    totals = await withTaskGroup(of: CompletedRead.self) { group in
                        var readAhead = DirectoryReadAhead(limit: max(0, ProcessInfo.processInfo.activeProcessorCount - 1))
                        let classification = StorageClassification.PathContext(path: root.path)
                        let hidden = opened.expected.isHidden || StorageClassification.isHiddenPath(root)
                        let result = await walk(opened, classification: classification, hidden: hidden,
                                                readAhead: &readAhead, group: &group)
                        group.cancelAll()
                        return result
                    }
                    if !Task.isCancelled {
                        try withoutDatalessMaterialization {
                            checkRootAfterScan(root, expected: opened.expected, issues: &issues)
                        }
                    }
                } catch { issues.record(root, error.localizedDescription) }
            }
        }
        currentTopLevel = nil
        publishProgress(force: true)
        return diskReport(root: root, children: children, largest: largest, measured: totals,
                          issues: issues, cancelled: Task.isCancelled)
    }

    mutating func finishTree(partial: Bool) -> RoomTreeNode {
        guard var tree else { preconditionFailure("A retained scan must supply a tree builder.") }
        return tree.finish(partial: partial)
    }

    private struct Frame {
        let contents: ReadDirectory
        let path: String
        let name: String
        let prefix: String
        let classification: StorageClassification.PathContext
        let hidden: Bool
        let partialBefore: Int
        var index = 0
        var prefetchIndex = 0
        var totals = DiskTotals()

        func job(for name: String, metadata: DiskMetadata, policy: DiskScanPolicy?) -> DirectoryJob {
            let path = prefix + name
            return DirectoryJob(parent: contents.directory, expected: metadata, name: name, path: path,
                                reader: DiskDirectoryReader(policy: policy?.filter(in: path, name: name)))
        }
    }

    private mutating func frame(_ contents: ReadDirectory, path: String, name: String,
                                classification: StorageClassification.PathContext, hidden: Bool) -> Frame {
        let partialBefore = issues.partialEventCount
        if let issue = contents.listing.readIssue { issues.record(itemURL(path), issue) }
        for _ in 0..<contents.listing.invalidNames {
            issues.record(itemURL(path), "A filename could not be decoded safely and was skipped.")
        }
        return Frame(contents: contents, path: path, name: name, prefix: path == "/" ? path : path + "/",
                     classification: classification, hidden: hidden, partialBefore: partialBefore)
    }

    private mutating func walk(_ opened: ReadDirectory, classification: StorageClassification.PathContext, hidden: Bool,
                               readAhead: inout DirectoryReadAhead, group: inout TaskGroup<CompletedRead>) async -> DiskTotals {
        var stack = [frame(opened, path: root.path, name: root.lastPathComponent, classification: classification, hidden: hidden)]
        while let level = stack.indices.last {
            if Task.isCancelled || stack[level].index == stack[level].contents.listing.entries.count {
                let finished = stack.removeLast()
                if !Task.isCancelled, finished.contents.directory.metadata()?.directoryIdentity != finished.contents.expected.directoryIdentity {
                    issues.record(itemURL(finished.path), diskDirectoryChanged)
                }
                if level == 0 { return finished.totals }
                let partial = Task.isCancelled || issues.partialEventCount != finished.partialBefore
                tree?.leaveDirectory(partial: partial)
                stack[level - 1].totals.add(finished.totals)
                if level == 1 {
                    children.append(diskItem(url: itemURL(finished.path), isDirectory: true, totals: finished.totals,
                        hidden: finished.hidden, modifiedAt: finished.contents.expected.modifiedAt))
                    completeTopLevel(partialBefore: finished.partialBefore)
                }
                continue
            }

            if level + 1 < 128 {
                fillReadAhead(&stack[level], readAhead: &readAhead, group: &group)
            }
            let entry = stack[level].contents.listing.entries[stack[level].index]
            stack[level].index += 1
            currentName = stack[level].name
            if level == 0 { currentTopLevel = entry.name }
            publishProgress()
            if Task.isCancelled { continue }
            let partialBefore = issues.partialEventCount
            currentName = entry.name
            if let directory = entry.directory, level + 1 < 128, seenDirectories.insert(directory.inode).inserted {
                let job = stack[level].job(for: entry.name, metadata: directory, policy: policy)
                switch await readAhead.take(job, group: &group) {
                case let .success(contents):
                    tree?.enterDirectory(entry.name)
                    let classification = stack[level].classification.appending(entry.name.lowercased())
                    let hidden = stack[level].hidden || entry.name.hasPrefix(".") || directory.isHidden
                    stack.append(frame(contents, path: job.path, name: entry.name, classification: classification, hidden: hidden))
                    continue
                case let .failure(error):
                    issues.record(itemURL(job.path), error.message)
                    skipped(entry, isDirectory: true, frame: stack[level], isTopLevel: level == 0)
                }
            } else {
                measure(entry, frame: &stack[level], isTopLevel: level == 0, depth: level + 1)
            }
            if level == 0 { completeTopLevel(partialBefore: partialBefore) }
        }
        preconditionFailure("A traversal must have a root frame.")
    }

    private func fillReadAhead(_ frame: inout Frame, readAhead: inout DirectoryReadAhead, group: inout TaskGroup<CompletedRead>) {
        frame.prefetchIndex = max(frame.prefetchIndex, frame.index)
        while readAhead.hasRoom && frame.prefetchIndex < frame.contents.listing.orderedCount {
            let entry = frame.contents.listing.entries[frame.prefetchIndex]
            frame.prefetchIndex += 1
            guard let metadata = entry.directory, !seenDirectories.contains(metadata.inode) else { continue }
            readAhead.offer(frame.job(for: entry.name, metadata: metadata, policy: policy), group: &group)
        }
    }

    private mutating func measure(_ entry: DiskDirectoryEntry, frame: inout Frame, isTopLevel: Bool, depth: Int) {
        switch entry.state {
        case let .skipped(reason):
            issues.record(itemURL(frame.prefix + entry.name), reason)
            skipped(entry, isDirectory: true, frame: frame, isTopLevel: isTopLevel)
        case let .unreadable(code):
            issues.record(itemURL(frame.prefix + entry.name), "This item could not be inspected: \(systemMessage(code)).")
            skipped(entry, isDirectory: false, frame: frame, isTopLevel: isTopLevel)
        case let .measured(metadata):
            if metadata.isRegular {
                measureFile(entry.name, metadata: metadata, frame: &frame, isTopLevel: isTopLevel)
            } else if metadata.isDirectory {
                if depth >= 128 { issues.record(itemURL(frame.prefix + entry.name), diskDepthLimitIssue) }
                else { issues.repeatedDirectories += 1 }
                skipped(entry, isDirectory: true, frame: frame, isTopLevel: isTopLevel)
            } else {
                if metadata.isSymbolicLink { issues.symbolicLinks += 1 }
                else { issues.specialItems += 1 }
                skipped(entry, isDirectory: false, frame: frame, isTopLevel: isTopLevel)
            }
        }
    }

    private mutating func measureFile(_ name: String, metadata: DiskMetadata, frame: inout Frame, isTopLevel: Bool) {
        var firstAllocation = true
        if metadata.linkCount > 1 {
            issues.sawSharedAllocation = true
            firstAllocation = seenHardLinks.insert(metadata.inode).inserted
        }
        let bytes = firstAllocation ? metadata.allocatedBytes : 0
        let hidden = frame.hidden || name.hasPrefix(".") || metadata.isHidden
        let category = frame.classification.category(for: name)
        let kind = StorageKind.kind(category: category, isHidden: hidden)
        frame.totals.addFile(allocated: bytes, logical: metadata.logicalBytes, category: category, kind: kind, hidden: hidden)
        visitedFiles += 1
        allocatedBytes += bytes
        tree?.measureFile(name, bytes: bytes, kind: kind?.rawValue)

        let keep = firstAllocation && largest.couldKeep(allocated: bytes, logical: metadata.logicalBytes, path: frame.prefix + name)
        if isTopLevel || keep {
            let totals = DiskTotals.file(allocatedBytes: bytes, logicalBytes: metadata.logicalBytes, category: category, isHidden: hidden)
            let item = diskItem(url: itemURL(frame.prefix + name), isDirectory: false, totals: totals,
                                category: category, hidden: hidden, modifiedAt: metadata.modifiedAt)
            if keep { largest.offer(item) }
            if isTopLevel { children.append(item) }
        }
        publishProgress()
    }

    private mutating func skipped(_ entry: DiskDirectoryEntry, isDirectory: Bool, frame: Frame, isTopLevel: Bool) {
        tree?.skip(entry.name, isDirectory: isDirectory)
        if isTopLevel {
            children.append(diskItem(url: itemURL(frame.prefix + entry.name), isDirectory: isDirectory, totals: DiskTotals()))
        }
    }

    private mutating func completeTopLevel(partialBefore: Int) {
        guard tree != nil, progress != nil, !Task.isCancelled, let item = children.last else { return }
        completedTopLevel.append(DiskTopLevelRoom(name: item.name, bytes: item.allocatedBytes, files: item.fileCount,
            kindBytes: Dictionary(uniqueKeysWithValues: item.kindAllocatedBytes.map { ($0.key.rawValue, $0.value) }),
            isPartial: issues.partialEventCount != partialBefore))
    }

    private mutating func publishProgress(force: Bool = false) {
        guard let progress else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastProgress) >= progressInterval else { return }
        lastProgress = now
        progress(DiskScanProgress(visitedFiles: visitedFiles, allocatedBytes: allocatedBytes, currentName: currentName,
            topLevelTotal: topLevelTotal, currentTopLevel: currentTopLevel, completedTopLevel: completedTopLevel))
        completedTopLevel.removeAll(keepingCapacity: true)
    }

    private func itemURL(_ path: String) -> URL {
        path == root.path ? root : URL(fileURLWithPath: path, isDirectory: false)
    }
}

private struct ReadDirectory: Sendable {
    let directory: DiskOpenDirectory
    let listing: DiskDirectoryListing
    let expected: DiskMetadata
}

private struct DirectoryJob: Sendable {
    let parent: DiskOpenDirectory
    let expected: DiskMetadata
    let name: String
    let path: String
    let reader: DiskDirectoryReader

    func read() -> Result<ReadDirectory, DiskMapFailure> {
        do {
            return try withoutDatalessMaterialization {
                let directory = try parent.openChild(name, expected: expected)
                return .success(ReadDirectory(directory: directory, listing: reader.read(directory), expected: expected))
            }
        } catch let failure as DiskMapFailure {
            return .failure(failure)
        } catch {
            return .failure(DiskMapFailure(error.localizedDescription))
        }
    }
}

private struct CompletedRead: Sendable {
    let job: DirectoryJob
    let result: Result<ReadDirectory, DiskMapFailure>
}

private struct DirectoryReadAhead {
    let limit: Int
    private var expected: [String: DiskInode] = [:]
    private var reserved: Set<DiskInode> = []
    private var ready: [String: Result<ReadDirectory, DiskMapFailure>] = [:]

    var hasRoom: Bool { expected.count < limit }

    mutating func offer(_ job: DirectoryJob, group: inout TaskGroup<CompletedRead>) {
        guard hasRoom, !Task.isCancelled, reserved.insert(job.expected.inode).inserted else { return }
        expected[job.path] = job.expected.inode
        group.addTask { CompletedRead(job: job, result: job.read()) }
    }

    mutating func take(_ job: DirectoryJob, group: inout TaskGroup<CompletedRead>) async -> Result<ReadDirectory, DiskMapFailure> {
        guard let inode = expected[job.path] else { return job.read() }
        defer {
            expected.removeValue(forKey: job.path)
            reserved.remove(inode)
        }
        if let result = ready.removeValue(forKey: job.path) { return result }
        while let finished = await group.next() {
            if finished.job.path == job.path { return finished.result }
            ready[finished.job.path] = finished.result
        }
        preconditionFailure("A scheduled directory must have a read result.")
    }
}
