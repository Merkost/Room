import Foundation
#if !ROOM_APP_STORE
import Darwin
#endif

/// A cache with one folder per version of its tool. A running version holds its own folder and leaves the others free,
/// so one build doesn't keep every old version in place. Folders all versions share keep the ordinary rule.
public enum CacheToolVersions: Sendable {
    case gradle

    /// What the running copies of the tool hold.
    enum Use: Equatable, Sendable {
        case versions(Set<String>)
        /// A copy is starting and hasn't opened its version yet.
        case everyVersion
    }

    var title: String { "Gradle" }

    /// The processes whose open files are asked for. Gradle and its workers always run as Java.
    var processNames: Set<String> { ["java"] }

    /// Apps that read out of every version's folder while they're open: editors index the unpacked libraries in there.
    var readers: [String] { ["studio", "idea"] }

    /// Said after "Gradle 9.6.1 is running."
    var release: String { "It quits by itself three hours after its last build, or when you run gradle --stop. Then scan again." }

    /// "9.6.1", "8.14" and "9.0-rc-1" are versions. "modules-2" and "build-cache-1" are shared by all of them.
    func version(ofFolder name: String) -> String? {
        let parts = name.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let numbers = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(numbers.count), numbers.allSatisfy({ !$0.isEmpty && $0.allSatisfy(Self.isDigit) }) else { return nil }
        if parts.count == 2 {
            guard !parts[1].isEmpty, parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-+.".contains($0)) }) else { return nil }
        }
        return name
    }

    /// Reads the versions off the files each process holds open: the tool's own `gradle-core-9.6.1.jar`, or anything
    /// inside `caches/9.6.1`. Java keeps its jars open for as long as it runs.
    func use(cache: URL, openFiles: [[String]]) -> Use {
        let inside = cache.path + "/"
        var found: Set<String> = []
        for files in openFiles {
            var own: Set<String> = []
            var starting = false
            for path in files {
                if path.hasPrefix(inside), let folder = path.dropFirst(inside.count).split(separator: "/").first,
                   let version = version(ofFolder: String(folder)) { own.insert(version) }
                guard path.hasSuffix(".jar"), let name = path.split(separator: "/").last else { continue }
                if name == "gradle-wrapper.jar" { starting = true }
                if let jar = Self.ownJars.first(where: name.hasPrefix),
                   let version = version(ofFolder: String(name.dropFirst(jar.count).dropLast(".jar".count))) { own.insert(version) }
            }
            if starting, own.isEmpty { return .everyVersion }
            found.formUnion(own)
        }
        return .versions(found)
    }

    /// Parts of Gradle itself, named with its version. Plugins have jars like "gradle-8.11.1.jar" and say nothing.
    private static let ownJars = ["gradle-base-services-", "gradle-core-", "gradle-daemon-main-", "gradle-launcher-", "gradle-cli-main-"]

    private static func isDigit(_ character: Character) -> Bool { ("0"..."9").contains(character) }
}

#if !ROOM_APP_STORE
/// The files your own running processes hold open, one list per process. Only names are read, they are compared and
/// dropped, and a process that can't be asked is an error, never an empty answer.
enum OpenFilesByProcess {
    static func paths(ofProcessesNamed names: Set<String>) throws -> [[String]] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { throw CocoaError(.fileReadUnknown) }
        var pids = [pid_t](repeating: 0, count: Int(count) + 256)
        let filled = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard filled > 0 else { throw CocoaError(.fileReadUnknown) }
        return try pids.prefix(Int(filled)).compactMap { pid in
            guard pid > 0, let name = name(of: pid), names.contains(name) else { return nil }
            if let files = files(of: pid) { return files }
            // It quit while Room was looking. Anything still running has to answer.
            guard self.name(of: pid) == nil else { throw CocoaError(.fileReadNoPermission) }
            return nil
        }
    }

    /// The name of one of your own live processes. Nil for other people's, and for one that has quit.
    static func name(of pid: pid_t) -> String? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == getuid(), info.pbi_status != UInt32(SZOMB) else { return nil }
        return withUnsafeBytes(of: info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static func files(of pid: pid_t) -> [String]? {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return nil }
        var open = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 64)
        let used = open.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard used > 0 else { return nil }
        return open.prefix(Int(used) / stride).compactMap { file in
            guard file.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { return nil }
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.stride)
            // A file closed since the list was made has nothing to say.
            guard proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { return nil }
            return withUnsafeBytes(of: info.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
    }
}
#endif
