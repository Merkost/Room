#if !ROOM_APP_STORE
import Foundation
import Testing
@testable import RoomApp
@testable import RoomCore

/// Made-up worktree scans for the rows, the model and the review.
enum MadeUpWorktrees {
    static let now = Date(timeIntervalSince1970: 1_780_000_000)
    static let gb: Int64 = 1_000_000_000

    static func tree(_ name: String, project: String = "shop", in home: URL = URL(fileURLWithPath: "/sample", isDirectory: true),
                     branch: String? = "fix-login", builds: [(String, Int64, WorktreeBuildHold?)] = [],
                     other: Int64 = 0, partial: Bool = false, changed: Date? = now - 86_400,
                     kind: DeveloperProjectKind = .node) -> WorktreeBuilds {
        let tree = home.appendingPathComponent(".codex/worktrees/\(name)", isDirectory: true)
        return WorktreeBuilds(tree: tree, repository: home.appendingPathComponent("code/\(project)", isDirectory: true),
            branch: branch, tool: "Codex",
            builds: builds.map { folder, bytes, hold in
                // A name no rule lists stands for a folder only the cache marker proves.
                WorktreeBuild(url: tree.appendingPathComponent(folder, isDirectory: true), name: folder,
                              proof: folder == "cache" ? .marker : .rule(folder == "target" ? .rust : kind),
                              bytes: bytes, device: 1, inode: 2, hold: hold)
            },
            otherBytes: other, partial: partial, lastChanged: changed, inUse: false)
    }

    static func scan(_ worktrees: [WorktreeBuilds], unchecked: Int = 0) -> WorktreeBuildScan {
        WorktreeBuildScan(worktrees: worktrees, unchecked: unchecked, scannedAt: now)
    }

    static func item(_ url: URL, bytes: Int64, repository: URL? = nil, partial: Bool = false) -> AgentWorkItem {
        AgentWorkItem(id: url.path, url: url, title: url.lastPathComponent, owner: .codex, repositoryURL: repository,
            gitAdminURL: nil, gitCommonURL: nil, branch: "main", head: nil, lastActivityAt: nil, allocatedBytes: bytes,
            isPartial: partial, changedCount: 0, untrackedCount: 0, ignoredCount: 0, processIDs: [],
            isLinkedWorktree: true, isLocked: false, isPrunable: false, heldReasons: [], pushVerification: .notChecked)
    }
}

struct RoomWorktreeBuildRowsTests {
    private typealias Made = MadeUpWorktrees
    private let gb = MadeUpWorktrees.gb
    private let now = MadeUpWorktrees.now

    private func rows(_ worktrees: [WorktreeBuilds], others: [AgentWorkItem] = [], keepDependencies: Bool = false,
                      keptProjects: RoomProjectKeeps = [], protected: [String] = [])
        -> RoomDeveloperModel.WorktreeRows {
        RoomWorktreeBuildRows.rows(Made.scan(worktrees), others: others, keepDependencies: keepDependencies,
                                   keptProjects: keptProjects, protected: protected.map(RoomProtectionPath.init), now: now)
    }

    @Test func aRowSaysWhatGoesWhenAndWhere() throws {
        let found = rows([
            Made.tree("small", builds: [(".next", gb, nil)], other: gb, changed: now - 14 * 3_600),
            Made.tree("big", builds: [("node_modules", 3 * gb, nil), (".next", 700_000_000, nil)], other: 2 * gb,
                      changed: now - 12 * 60),
            Made.tree("locked", builds: [(".next", 20 * gb, .inUse)]),
            Made.tree("old", builds: [(".next", gb / 2, nil)], changed: now - 3 * 86_400),
            Made.tree("docs", project: "notes", other: 100_000_000),
        ])
        #expect(found.ready.map(\.name) == ["big", "small", "old", "locked"])
        #expect(found.ready.map(\.meta).prefix(3) == [
            "\(RoomFormat.gb(3_700_000_000)) builds · 12 minutes ago · shop",
            "\(RoomFormat.gb(gb)) builds · 14 hours ago · shop",
            "\(RoomFormat.gb(gb / 2)) builds · 3 days ago · shop",
        ])
        let big = try #require(found.ready.first)
        #expect(big.bytes == 5_700_000_000 && !big.partial && big.branch == "fix-login" && big.project == "shop")
        #expect(big.id == "/sample/.codex/worktrees/big")
        #expect(found.none.map(\.name) == ["docs"] && found.none.first?.meta == "notes")

        // What only the sheet knows has no builds; what both know counts once, with the new scan's size.
        let known = URL(fileURLWithPath: "/sample/.codex/worktrees/docs", isDirectory: true)
        let only = URL(fileURLWithPath: "/sample/.codex/worktrees/gone", isDirectory: true)
        let both = rows([Made.tree("docs", project: "notes", other: gb)], others: [
            Made.item(known, bytes: 9 * gb),
            Made.item(only, bytes: 2 * gb, repository: URL(fileURLWithPath: "/sample/code/shop"), partial: true),
        ])
        #expect(both.ready.isEmpty && both.none.map(\.name) == ["docs"] && both.unchecked.map(\.name) == ["gone"])
        #expect(both.none.first?.meta == "notes" && both.unchecked.first?.meta == "shop")
        let total = RoomWorktreeBuildRows.total(both)
        #expect(total.bytes == 3 * gb && total.partial)

        let scan = Made.scan([Made.tree("a", builds: [(".next", gb, .inUse), ("node_modules", gb, nil)], other: 7 * gb)])
        #expect(RoomWorktreeBuildRows.buildBytes(scan) == 2 * gb && RoomWorktreeBuildRows.buildBytes(nil) == 0)
    }

    /// Git gave no answer, relative links, a repository that is gone, a skipped folder or a stopped check: whatever
    /// the cause, the scan lacks the worktree and only the older sheet still lists it.
    @Test func whatTheCheckNeverLookedAtIsNotChecked() throws {
        let code = URL(fileURLWithPath: "/sample/code", isDirectory: true)
        func item(_ name: String, _ bytes: Int64, partial: Bool = false) -> AgentWorkItem {
            Made.item(URL(fileURLWithPath: "/sample/.codex/worktrees/\(name)", isDirectory: true), bytes: bytes,
                      repository: code.appendingPathComponent("atlas"), partial: partial)
        }
        let found = rows([Made.tree("seen", other: gb), Made.tree("built", builds: [(".next", gb, nil)])],
                         others: [item("small", gb, partial: true), item("seen", 9 * gb), item("big", 3 * gb)])
        #expect(found.ready.map(\.name) == ["built"] && found.none.map(\.name) == ["seen"])
        #expect(found.unchecked.map(\.name) == ["big", "small"])
        #expect(found.unchecked.allSatisfy { $0.meta == "atlas" && $0.movable.isEmpty && $0.held.isEmpty })

        let total = RoomWorktreeBuildRows.total(found)
        #expect(total.bytes == 6 * gb && total.partial)
        let matching = RoomWorktreeBuildRows.matching(found, "big")
        #expect(matching.ready.isEmpty && matching.none.isEmpty && matching.unchecked.map(\.name) == ["big"])

        let row = try #require(found.unchecked.first)
        #expect(RoomWorktreeBuildRows.help(row, hidden: false) == "Not checked\nBranch main")
        #expect(RoomWorktreeBuildRows.label(row, on: false, hidden: false).contains("not checked"))
        #expect(RoomWorktreeBuildRows.help(row, hidden: true) == "Not checked")
        #expect(RoomWorktreeBuildRows.label(row, on: false, hidden: true) == "Worktree, name hidden, not checked")
        let seen = try #require(found.none.first)
        #expect(!RoomWorktreeBuildRows.label(seen, on: false, hidden: false).contains("not checked"))
    }

    @Test func aLockSaysWhy() {
        let cases: [(WorktreeBuildHold, String)] = [
            (.inUse, "In use now"), (.written(now - 12 * 60), "Written 12 minutes ago"),
            (.written(now - 20), "Written 1 minute ago"), (.unread, "Room couldn’t check it"),
            (.checkout, "Holds a Git checkout"), (.archive, "Holds an Xcode archive"),
        ]
        for (hold, words) in cases {
            let found = rows([Made.tree("a", builds: [(".next", gb, hold)])])
            #expect(found.ready.first?.movable.isEmpty == true)
            #expect(found.ready.first?.meta == "\(words) · shop")
            #expect(found.ready.first?.held.first?.reason == words)
            #expect(found.ready.first?.partial == (hold == .unread))
        }
        // The biggest build speaks for the row.
        let mixed = rows([Made.tree("a", builds: [(".next", gb, .inUse), ("node_modules", 2 * gb, .unread)])])
        #expect(mixed.ready.first?.meta == "Room couldn’t check it · shop")
        #expect(rows([Made.tree("a", builds: [(".next", 0, nil)])]).ready.first?.movable.isEmpty == true)
    }

    @Test func partlyHeldRowsStillTick() throws {
        let row = try #require(rows([Made.tree("a", builds: [(".next", gb, nil), ("node_modules", 3 * gb, .inUse)])]).ready.first)
        #expect(row.movable.map(\.name) == [".next"] && row.held.map(\.build.name) == ["node_modules"])
        #expect(row.meta == "\(RoomFormat.gb(gb)) builds · yesterday · shop" && row.bytes == 4 * gb)
    }

    @Test func aProjectsRulesReachItsWorktrees() {
        let tree = Made.tree("a", builds: [("packages/app/node_modules", 2 * gb, nil), (".next", gb, nil)])
        func movable(_ protected: [String]) -> [String] {
            rows([tree], protected: protected).ready.first?.movable.map(\.name) ?? []
        }
        let all = ["packages/app/node_modules", ".next"]
        #expect(movable([]) == all)
        #expect(movable(["/sample/code/shop"]) == [])
        #expect(movable(["/sample/code/shop/packages/app"]) == [".next"])
        #expect(movable(["/sample/.codex/worktrees/a/.next"]) == ["packages/app/node_modules"])
        // A rule on something inside a build holds the build.
        #expect(movable(["/sample/code/shop/.next/reports"]) == ["packages/app/node_modules"])
        #expect(movable(["/sample/.codex/worktrees/a/.next/reports"]) == ["packages/app/node_modules"])
        #expect(movable(["/sample/code/shop/src", "/sample/code/shop-two"]) == all)

        let kept = rows([tree], protected: ["/sample/code/shop"]).ready.first
        #expect(kept?.meta == "Kept · shop" && kept?.held.map(\.reason) == ["Kept by your rules", "Kept by your rules"])
    }

    @Test func keepDependenciesKeepsMarkedFolders() {
        let tree = Made.tree("a", builds: [("node_modules", 3 * gb, nil), ("cache", 2 * gb, nil), (".next", gb, nil)])
        func movable(_ keep: Bool = false, _ projects: RoomProjectKeeps = []) -> [String] {
            rows([tree], keepDependencies: keep, keptProjects: projects).ready.first?.movable.map(\.name) ?? []
        }
        #expect(movable() == ["node_modules", "cache", ".next"])
        #expect(movable(true) == [".next"])
        for project in ["/sample/code/shop", "/sample/code/shop/web", "/sample/code"] {
            #expect(movable(false, [project]) == [".next"], "\(project)")
        }
        #expect(movable(false, ["/sample/code/notes"]) == ["node_modules", "cache", ".next"])
        let held = rows([tree], keepDependencies: true).ready.first?.held
        #expect(held?.map(\.reason) == ["Kept", "Kept"])
    }

    @Test func hideNamesNothing() throws {
        let row = try #require(rows([Made.tree("secret-name", project: "private-shop", builds: [
            ("node_modules", 3 * gb, nil), (".next", gb, .inUse),
        ], other: gb)]).ready.first)
        let shown = RoomWorktreeBuildRows.label(row, on: true, hidden: false)
        for part in ["secret-name", "private-shop", RoomFormat.gb(5 * gb), "chosen",
                     "node_modules  \(RoomFormat.gb(3 * gb))", ".next stays: In use now", "Branch fix-login"] {
            #expect(shown.contains(part), "\(part)")
        }
        #expect(RoomWorktreeBuildRows.label(row, on: false, hidden: false).contains("not chosen"))
        #expect(RoomWorktreeBuildRows.help(row, hidden: false) == """
            node_modules  \(RoomFormat.gb(3 * gb))
            .next stays: In use now
            Branch fix-login
            """)
        #expect(RoomWorktreeBuildRows.label(row, on: true, hidden: true) == "Worktree, name hidden, chosen")
        #expect(RoomWorktreeBuildRows.help(row, hidden: true).isEmpty)
        #expect(row.metaMask == .name)
        let masked = RoomHideMask.display(row.meta, kind: row.metaMask, hide: RoomHideState(isOn: true))
        #expect(!masked.contains { $0.isLetter || $0.isNumber })
    }

    @Test func theFilterReadsNameQuietLineProjectAndBranch() {
        let found = rows([
            Made.tree("fix-login", project: "shop", branch: "feature/oauth", builds: [(".next", gb, nil)]),
            Made.tree("dark-mode", project: "notes", branch: "theme", builds: [(".next", gb, .inUse)]),
            Made.tree("docs-pass", project: "atlas", branch: nil, other: gb),
        ])
        func names(_ filter: String) -> [String] {
            let matching = RoomWorktreeBuildRows.matching(found, filter)
            return (matching.ready + matching.none).map(\.name)
        }
        #expect(names("") == ["fix-login", "dark-mode", "docs-pass"])
        #expect(names("LOGIN") == ["fix-login"])
        #expect(names("in use") == ["dark-mode"])
        #expect(names("atlas") == ["docs-pass"])
        #expect(names("oauth") == ["fix-login"])
        #expect(names("nothing like it").isEmpty)
    }

    @Test func aTickedRowSaysTheDecimalItsTotalNeeds() throws {
        let found = rows([
            Made.tree("a", builds: [("node_modules", 1_800_000_000, nil), (".next", 400_000_000, nil),
                                    ("dist", gb, .inUse)]),
            Made.tree("locked", builds: [(".next", gb + gb / 5, .inUse)]),
        ])
        let row = try #require(found.ready.first)
        #expect(row.meta == "2 GB builds · yesterday · shop")
        #expect(RoomWorktreeBuildRows.shown(row, precise: true).meta == "2.2 GB builds · yesterday · shop")
        #expect(RoomWorktreeBuildRows.shown(row, precise: false) == row)
        // A locked row holds no figure that adds up to anything.
        let locked = try #require(found.ready.last)
        #expect(RoomWorktreeBuildRows.shown(locked, precise: true) == locked)
    }

    @Test func keepingDependenciesIsOfferedWhenABuildMustBeDownloadedAgain() {
        func offers(_ folder: String, _ hold: WorktreeBuildHold? = nil) -> Bool {
            RoomWorktreeBuildRows.offersKeepDependencies(rows([Made.tree("a", builds: [(folder, gb, hold)])]).ready)
        }
        #expect(offers("node_modules"))
        #expect(offers("node_modules", .inUse), "held now, but still listed")
        #expect(!offers(".next"))
        #expect(!RoomWorktreeBuildRows.offersKeepDependencies([]))
    }

    @Test func onlyALockedRowHasALockReason() throws {
        let found = rows([Made.tree("part", builds: [(".next", gb, nil), ("dist", gb, .inUse)]),
                          Made.tree("locked", builds: [(".next", gb, .written(now - 12 * 60))])])
        #expect(RoomWorktreeBuildRows.lockReason(try #require(found.ready.first)) == nil)
        #expect(RoomWorktreeBuildRows.lockReason(try #require(found.ready.last)) == "Written 12 minutes ago")
    }

    @Test func uncheckedWorktreesAreSaidBesideTheirListOrWhenTheyHaveNone() {
        func said(_ unchecked: Int, _ shown: RoomDeveloperPage.Kind, listed: Bool) -> Bool {
            RoomDeveloperWords.saysUnchecked(unchecked, shown: shown, listed: listed)
        }
        #expect(said(1, .worktrees, listed: true))
        #expect(!said(1, .projects, listed: true))
        #expect(said(1, .projects, listed: false), "with no Worktrees category it could not be seen")
        #expect(!said(0, .worktrees, listed: true))
        #expect(!said(0, .projects, listed: false))
    }
}
#endif
