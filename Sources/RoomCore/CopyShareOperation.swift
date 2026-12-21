#if !ROOM_APP_STORE
import Darwin
import Foundation

package struct CopyShareResult: Sendable {
    package fileprivate(set) var shared = 0
    package fileprivate(set) var bytes: Int64 = 0
    package fileprivate(set) var skipped = 0
    package fileprivate(set) var cancelled = false
    /// When macOS can't finish a rollback, preserve the remaining file for Finder.
    package fileprivate(set) var recovery: URL?
}

extension CopySharing {
    package func share(_ plan: CopySharePlan, selected: Set<URL>, protecting paths: [RoomProtectionPath] = [],
                       progress: (@Sendable (Int) -> Void)? = nil) async -> CopyShareResult {
        let pairs = plan.pairs.filter { selected.contains($0.file.url) }
        guard !pairs.isEmpty, pairs.count == selected.count, Set(pairs.map(\.id)) == selected,
              !pairs.contains(where: { selected.contains($0.source.url) }) else { return CopyShareResult() }
        let journal = self.journal
        return await DeveloperProjectScanner.offPool { stop in
            var result = CopyShareResult()
            var active: CopyShareActivity?
            var watched = Set<URL>()
            for pair in pairs {
                for case let checkout? in [pair.source.checkout, pair.file.checkout] {
                    watched.insert(checkout.tree)
                    watched.insert(checkout.admin)
                }
            }
            for (index, pair) in pairs.enumerated() {
                guard !stop.isStopped else { result.cancelled = true; break }
                let fresh = pairs.count <= 8 || active?.expired != false
                if fresh { active = CopyShareActivity(stop: stop, tracking: watched) }
                guard let active else {
                    if stop.isStopped { result.cancelled = true }
                    else { result.skipped += pairs.count - index }
                    break
                }
                let outcome: CopyShareTransaction.Outcome = (try? withoutDatalessMaterialization {
                    func allowed() -> Bool {
                        permits(pair.source, under: plan.root, protecting: paths)
                            && permits(pair.file, under: plan.root, protecting: paths)
                    }
                    func available(_ snapshot: CopyShareActivity?) -> Bool {
                        guard let snapshot else { return false }
                        return !snapshot.contains(pair.source) && !snapshot.contains(pair.file)
                    }
                    guard available(active), allowed() else { return .skipped }
                    // Room itself can have opened a preview since the batch started.
                    if !fresh, !available(CopyShareActivity(stop: stop, tracking: watched, scope: .here)) {
                        return .skipped
                    }
                    return CopyShareTransaction.perform(pair, stop: stop, journal: journal) {
                        // Recheck after long comparisons. Room now holds its own descriptors.
                        if active.expired, !available(CopyShareActivity(stop: stop, tracking: watched, scope: .otherApps)) {
                            return false
                        }
                        return allowed()
                    }
                }) ?? .skipped
                switch outcome {
                case .shared:
                    result.shared += 1
                    result.bytes += pair.bytes
                case .skipped:
                    if stop.isStopped { result.cancelled = true }
                    else { result.skipped += 1 }
                case .recover(let url):
                    result.recovery = url
                    return result
                }
                progress?(index + 1)
            }
            return result
        }
    }
}
#endif
