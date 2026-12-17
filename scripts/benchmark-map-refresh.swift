// Compile with RoomCore sources for an optimized, standalone measurement. See docs/MAP-REFRESH.md.
import Darwin
import Foundation

@main
struct MapRefreshBenchmark {
    enum Failure: Error { case missingMetrics, incomplete, missingVolume, child }
    enum Mode: String, CaseIterable { case full, prepare, quick }
    static let iterations = 9

    static func main() async throws {
        if CommandLine.arguments.count == 4,
           let mode = Mode(rawValue: CommandLine.arguments[1]), let count = Int(CommandLine.arguments[2]),
           [4, 64].contains(count) {
            try await run(mode, folders: count, dirty: CommandLine.arguments[3] == "write")
            return
        }
        // Fresh process per case so the high-water mark of a previous mode cannot affect another.
        print("files,change,mode,wall_ms,energy_mJ,peak_MiB,folders_reused")
        fflush(nil)
        for folders in [4, 64] {
            for change in ["none", "write"] {
                for mode in Mode.allCases where mode != .prepare || change == "none" {
                    let child = Process()
                    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
                    child.arguments = [mode.rawValue, String(folders), change]
                    try child.run()
                    child.waitUntilExit()
                    if child.terminationStatus != 0 { throw Failure.child }
                }
            }
        }
    }

    static func usage() throws -> rusage_info_v6 {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        guard result == 0 else { throw Failure.missingMetrics }
        return info
    }

    static func run(_ mode: Mode, folders: Int, dirty: Bool) async throws {
        let root = URL(fileURLWithPath: "/private/tmp/RoomRefresh-\(UUID())", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let perFolder = folders == 4 ? 32 : 256
        let contents = Data(repeating: 11, count: 4096)
        for folder in 0..<folders {
            let url = root.appendingPathComponent("Set-\(folder)", isDirectory: true)
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
            for i in 0..<perFolder { try contents.write(to: url.appendingPathComponent("\(i).jpg")) }
        }
        let engine = DiskMapEngine()
        guard let volume = try root.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString,
              let info = readSortStat(root.path) else { throw Failure.missingVolume }
        let device = UInt64(UInt32(bitPattern: info.st_dev))
        var seed: DiskRefreshSeed?
        var elapsed: [Double] = [], energy: [Double] = []
        var reused = 0
        for iteration in 0...iterations {
            if dirty && iteration > 0 {
                try Data(repeating: 17, count: iteration.isMultiple(of: 2) ? 4096 : 8192)
                    .write(to: root.appendingPathComponent("Set-0/0.jpg"))
            }
            let before = try usage()
            let start = DispatchTime.now().uptimeNanoseconds
            let scan: DiskTreeReport
            if mode == .full {
                scan = await engine.scanTree(url: root)
            } else {
                guard let value = await engine.refreshTree(url: root, volumeID: volume, device: device, using: seed),
                      let next = value.seed else { throw Failure.incomplete }
                if mode == .quick { seed = next }
                reused = value.reusedFolders
                scan = value.map
            }
            let end = DispatchTime.now().uptimeNanoseconds
            let after = try usage()
            let expected = folders * perFolder * 4096 + (dirty && !iteration.isMultiple(of: 2) ? 4096 : 0)
            guard !scan.report.isPartial, scan.report.logicalBytes == expected,
                  scan.report.fileCount == folders * perFolder else { throw Failure.incomplete }
            if iteration > 0 {
                elapsed.append(Double(end - start) / 1e6)
                energy.append(Double(after.ri_energy_nj - before.ri_energy_nj) / 1e6)
            }
        }
        let peak = Double(try usage().ri_lifetime_max_phys_footprint) / 1_048_576
        let values = [elapsed.sorted()[iterations / 2], energy.sorted()[iterations / 2], peak]
        let summary = values.map { String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), $0) }.joined(separator: ",")
        print("\(folders * perFolder),\(dirty ? "write" : "none"),\(mode.rawValue),\(summary),\(reused)")
    }
}
