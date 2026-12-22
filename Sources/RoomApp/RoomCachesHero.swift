// Clean Up and the shared review sheet: pure parts.
// Spec: CACHES-RECEIPTS-SPEC.md §3–§4, §6 (amends spec 07 §§1–5, 8).
import Foundation

// MARK: - Hero figures (CA-1..CA-3)

nonisolated struct RoomCachesHero: Equatable, Sendable {
    enum Primary: Equatable, Sendable { case check, chooseFolderAndCheck, review(Int64), checkAgain, none }
    var heroLabel: String
    var heroBytes: Int64?          // nil: no figure is drawn (nothing clearable / couldn't read / never checked)
    var foundBytes: Int64?
    var keptBytes: Int64?
    var lowerBound: Bool           // "≥" on found and kept
    var primary: Primary
    var disabledReason: String?

    struct Input: Equatable, Sendable {
        var hasReport: Bool            // a completed report this session (cleanup IDs exist in the engine)
        var remembered: Bool           // figures from a previous launch / pre-move report (no IDs)
        var partial: Bool              // stopped or partial measurement
        var store: Bool
        var storeHasFolders: Bool
        var totalBytes: Int64
        var clearableBytes: Int64      // after the ignore filter
        var selectedBytes: Int64
        var sourceCount: Int
        var readableSourceCount: Int
        var recentBytes: Int64 = 0     // yours to tick: nothing ticked, still reviewable
    }

    static func make(_ i: Input) -> RoomCachesHero {
        if !i.hasReport && !i.remembered && !i.partial {
            return RoomCachesHero(heroLabel: "", heroBytes: nil, foundBytes: nil, keptBytes: nil, lowerBound: false,
                primary: i.store && !i.storeHasFolders ? .chooseFolderAndCheck : .check, disabledReason: nil)
        }
        let kept = max(0, i.totalBytes - i.clearableBytes)
        if i.sourceCount > 0 && i.readableSourceCount == 0 {
            return RoomCachesHero(heroLabel: "Room couldn't read any caches.", heroBytes: nil, foundBytes: nil, keptBytes: nil,
                lowerBound: false, primary: i.store ? .chooseFolderAndCheck : .check, disabledReason: nil)
        }
        if i.partial {
            return RoomCachesHero(heroLabel: "Clearable", heroBytes: nil, foundBytes: i.totalBytes, keptBytes: kept,
                lowerBound: true, primary: .review(0), disabledReason: "Finish the scan to review")
        }
        if i.remembered {
            return RoomCachesHero(heroLabel: "Clearable", heroBytes: i.clearableBytes, foundBytes: i.totalBytes, keptBytes: kept,
                lowerBound: false, primary: .checkAgain, disabledReason: nil)
        }
        if i.clearableBytes <= 0 && i.recentBytes <= 0 {
            return RoomCachesHero(heroLabel: "Nothing is safe to clear right now.", heroBytes: nil, foundBytes: i.totalBytes,
                keptBytes: kept, lowerBound: false, primary: .none, disabledReason: nil)
        }
        let selecting = i.selectedBytes > 0
        return RoomCachesHero(heroLabel: selecting ? "Selected to clear" : "Clearable",
            heroBytes: selecting ? i.selectedBytes : i.clearableBytes, foundBytes: i.totalBytes, keptBytes: kept,
            lowerBound: false, primary: .review(i.selectedBytes),
            disabledReason: selecting ? nil : "Select at least one item")
    }
}

/// Clean Up's headline, supporting line and note: "22 GB to clear", what that does to the free space, or "All clear".
nonisolated struct RoomCachesWords: Equatable, Sendable {
    struct Input: Equatable, Sendable {
        var scanning = false
        var afterRestore = false
        var hasReport = false
        var partial = false
        var totalBytes: Int64 = 0
        var foundBytes: Int64 = 0
        var selectedBytes: Int64 = 0
        var freeBytes: Int64?
        var disk: RoomVolumeCapacity?
        var selectedDevice: UInt64?
        var measured = 0
        var readable = 0
        var checked = 0
        var toCheck = 0
        var unreadable = 0
        var rememberedBytes: Int64?
        var needsFolder = false
        var waitingBytes: Int64 = 0
        /// Everything ticked is made or downloaded again, and none of it is the person's own.
        var allComesBack = false
    }

    let headline: RoomHeadline
    let supporting: String
    let note: String

    static func make(_ i: Input) -> RoomCachesWords {
        let note = i.unreadable > 0
            ? "\(i.unreadable == 1 ? "1 place" : "\(i.unreadable) places") could not be read. Room left \(i.unreadable == 1 ? "it" : "them") alone."
            : "Nothing moves without a review. Everything goes to Trash."
        if i.scanning {
            // Counts finished places, as the dock tile and Overview do.
            let line = i.toCheck > 0 ? "\(min(i.checked, i.toCheck)) of \(i.toCheck) places scanned" : "Scanning caches"
            let headline: RoomHeadline = i.foundBytes > 0
                ? RoomHeadline(figure: RoomFormat.gb(i.foundBytes), words: "found so far")
                : .words("Scanning")
            return RoomCachesWords(headline: headline, supporting: line, note: note)
        }
        if i.afterRestore {
            return RoomCachesWords(headline: .words("Scan again"),
                                   supporting: "Restored items are back. A new scan shows what can go now.", note: note)
        }
        if i.hasReport || i.partial {
            if i.measured > 0 && i.readable == 0 {
                return RoomCachesWords(headline: .words("Could not read"),
                                       supporting: "Room could not read the caches. Look at folder access and try again.", note: note)
            }
            if i.foundBytes > 0 {
                if i.partial {
                    return RoomCachesWords(headline: RoomHeadline(figure: RoomFormat.lowerBound(i.foundBytes), words: "found"),
                                           supporting: "Finish the scan to review", note: note)
                }
                let supporting: String
                if i.selectedBytes <= 0 {
                    supporting = "Pick what you no longer need"
                } else if i.allComesBack {
                    supporting = "Things that rebuild or download again. None of your own files are ticked."
                } else if let disk = i.disk, let future = disk.projectedFree(gaining: i.selectedBytes, from: i.selectedDevice) {
                    supporting = RoomCleanUpList.beforeMove(freeBytes: disk.freeBytes, freeAfter: future)
                } else {
                    supporting = "Review what you’ve chosen"
                }
                return RoomCachesWords(headline: RoomCleanUpList.headline(going: i.selectedBytes, found: i.foundBytes),
                                       supporting: supporting, note: note)
            }
            if i.partial && i.totalBytes == 0 {
                return RoomCachesWords(headline: .words("Scan incomplete"),
                                       supporting: "Start a new scan to see what can go.", note: note)
            }
            return RoomCachesWords(headline: .words("All clear"),
                                   supporting: i.waitingBytes > 0
                                       ? RoomCleanUpList.supporting(going: i.waitingBytes, freeBytes: i.freeBytes)
                                       : "Nothing needs clearing right now",
                                   note: note)
        }
        if let remembered = i.rememberedBytes, remembered > 0 {
            return RoomCachesWords(headline: RoomHeadline(figure: RoomFormat.gb(remembered), words: "at the last scan"),
                                   supporting: RoomCachesReadyCopy.lead(needsFolder: i.needsFolder), note: note)
        }
        return RoomCachesWords(headline: .words("Find what can go"),
                               supporting: RoomCachesReadyCopy.lead(needsFolder: i.needsFolder), note: note)
    }
}
