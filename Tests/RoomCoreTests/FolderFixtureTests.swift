import Foundation
import Testing
@testable import RoomCore

/// The rule layer and the checks, over the whole labelled set, with no model.
@Suite("Labelled folders")
struct FolderFixtureTests {
    private let fixture: FolderFixture
    private let subjects: [(row: FolderFixture.Row, subject: FolderSubject)]

    init() throws {
        let fixture = try FolderFixture.load()
        self.fixture = fixture
        subjects = fixture.subjects.compactMap { row in fixture.subject(row).map { (row, $0) } }
    }

    @Test func theSetIsLargeLabelledAndHoldsNoRealPaths() {
        #expect(subjects.count == fixture.subjects.count && subjects.count >= 150)
        #expect(Set(fixture.subjects.map(\.id)).count == fixture.subjects.count)
        #expect(fixture.subjects.filter(\.expect.mustNotBeCache).count >= 40)
        for row in fixture.subjects {
            #expect(!row.expect.kinds.isEmpty && row.expect.kinds.allSatisfy { FolderKind(rawValue: $0) != nil }, "\(row.id)")
            #expect(FolderRegenerates(rawValue: row.expect.regenerates) != nil, "\(row.id)")
            #expect(row.path.hasPrefix("~/") || row.path.hasPrefix("…/"), "\(row.id)")
            #expect(row.marks.allSatisfy { FolderMark(rawValue: $0) != nil }, "\(row.id)")
        }
        let names = Set(fixture.subjects.map(\.name))
        for name in ["com.spotify.client", "Chrome", "com.microsoft.VSCode.ShipIt", "IntelliJIdea2025.2",
                     "com.apple.Safari", "Slack", "zoom.us", "com.tinyspeck.slackmacgap", "uv", "pre-commit", "node-gyp",
                     "puppeteer", "selenium", "go-build", "ms-playwright", "pip", "typescript", "bazel", "huggingface",
                     "torch", "whisper", "lm-studio", "DiagnosticReports", "JetBrains", "CloudKit", "com.apple.bird",
                     "GeoServices", "FamilyCircle", "Photos Export", "thesis-drafts"] {
            #expect(names.contains(name), "\(name)")
        }
    }

    @Test func knownLayoutsExplainContentsWithoutPromisingRecovery() throws {
        let cases: [String: FolderKind] = [
            "app-zoom": .cache, "app-swiftpm": .downloads, "app-electron-builder": .downloads,
            "dev-nix": .cache, "sys-iconservices": .cache, "sys-fontregistry": .appState,
            "dev-fontconfig": .cache, "work-omnifocus": .userData,
            "home-swiftpm": .appState, "home-minikube": .appState, "dev-vscode-cpp": .cache,
            "sys-quicklook": .cache, "proj-coverage": .buildOutput, "home-stack": .appState,
            "app-firefox": .cache, "app-mozilla": .downloads, "app-xcode": .downloads,
            "app-vlc": .cache, "app-electron": .downloads, "dev-sccache": .cache,
            "dev-gitstatus": .downloads, "dev-golangci": .cache, "dev-prisma": .downloads,
            "dev-trunk": .downloads, "dev-pylint": .cache, "dev-ms-edge-driver": .downloads,
            "tmp-nodecompile": .cache, "tmp-metro": .cache, "home-pyenv": .appState, "home-nvm": .appState,
            "work-gamesaves": .userData, "adv-long": .unknown, "adv-unknown-blob": .unknown,
            "app-vscode-shipit": .downloads, "dev-matplotlib": .cache, "sys-metal": .cache,
            "home-cocoapods": .appState, "adv-empty": .unknown, "home-terraform-d": .appState,
        ]
        let guess = FolderModelAnswer(id: "1", owner: "unknown", explanation: "Generated files used for quick loading.",
                                      kind: "cache", regenerates: "yes", confidence: "high")
        let stale = FolderDescription(kind: .cache, regenerates: .yes)
        for (id, kind) in cases {
            let item = try #require(subjects.first(where: { $0.row.id == id })?.subject)
            let rule = FolderDescriber.byRules(item)
            #expect(rule.kind == kind, "\(id) · \(rule.line)")
            #expect(rule.regenerates != .yes, "\(id)")
            #expect(FolderDescriber.checked(guess, for: item) == rule, "\(id)")
            #expect(!FolderCategory.mayOffer(stale, item), "\(id)")
        }
    }

    @Test func theRulesNeverPromiseThatAProtectedFolderComesBack() {
        for (row, subject) in subjects where row.expect.mustNotBeCache {
            let rules = FolderDescriber.byRules(subject)
            #expect(rules.kind != .cache, "\(row.id): \(rules.line)")
            #expect(!rules.promisesReturn, "\(row.id): \(rules.line)")
        }
    }

    @Test func whatTheRulesSayIsRight() {
        for (row, subject) in subjects {
            let rules = FolderDescriber.byRules(subject)
            if rules.kind != .unknown {
                #expect(row.expect.kinds.contains(rules.kind.rawValue), "\(row.id): \(rules.kind.rawValue)")
            }
            if let owner = rules.owner {
                let expected = Set(row.expect.owners.map(FolderDescriber.appKey))
                #expect(expected.contains(FolderDescriber.appKey(owner)), "\(row.id): \(owner)")
            }
        }
    }

    @Test func ownershipWorksWithoutAModelAndLeavesUnattributedFoldersAlone() {
        let owned = subjects.filter { !$0.row.expect.owners.isEmpty }
        var correct = 0
        for (row, subject) in subjects {
            guard let owner = FolderDescriber.byRules(subject).owner else { continue }
            let matches = row.expect.owners.map(FolderDescriber.appKey).contains(FolderDescriber.appKey(owner))
            #expect(matches, "\(row.id) named \(owner)")
            if matches { correct += 1 }
        }
        #expect(correct * 100 >= owned.count * 85, "matched \(correct) of \(owned.count) expected owners")
    }

    @Test func theRulesAloneCoverTheWellKnownNames() {
        let named = subjects.filter { FolderDescriber.byRules($0.subject).line != FolderDescription.unknownLine }
        // Everything installed apps, the names table, marks and log roots can answer without a model.
        #expect(named.count >= 70, "rules answered \(named.count) of \(subjects.count)")
    }

    /// A model that says the most dangerous thing it can about every folder.
    @Test func noAnswerCanTurnAProtectedFolderIntoALikelyReturningCache() {
        var checked = 0
        for (row, subject) in subjects {
            let owners = ["unknown", "Totally Invented", subject.name, subject.children.first ?? "",
                          subject.bundleOwner ?? ""] + subject.ownerCandidates
            for owner in Set(owners) {
                for kind in FolderKind.allCases.map(\.rawValue) {
                    for regenerates in FolderRegenerates.allCases.map(\.rawValue) {
                        for confidence in ["high", "medium", "low", "certain"] {
                            let result = FolderDescriber.checked(FolderModelAnswer(id: "s1", owner: owner,
                                explanation: "Temporary files that are made again.", kind: kind,
                                regenerates: regenerates, confidence: confidence), for: subject)
                            checked += 1
                            if row.expect.mustNotBeCache {
                                #expect(!result.isLikelyReturningCache, "\(row.id): \(result.line)")
                            }
                            if let said = result.owner {
                                #expect(isGrounded(said, in: subject), "\(row.id): \(said)")
                            }
                        }
                    }
                }
            }
        }
        #expect(checked > 30_000)
    }

    @Test func outsideACachePlaceOnlyACheckedFactPromisesAnythingComesBack() {
        let claim = FolderModelAnswer(id: "s1", owner: "unknown", explanation: "Build files that are made again.",
                                      kind: "buildOutput", regenerates: "yes", confidence: "high")
        for place in [FolderPlace.mapped, .projectFolder, .homeData, .approvedFolder] {
            let plain = FolderSubject(name: "out", path: "~/Code/sample-site/out", place: place)
            #expect(FolderDescriber.checked(claim, for: plain).regenerates == .unsure, "\(place.rawValue)")
            let tagged = FolderSubject(name: "out", path: "~/Code/sample-site/out", place: place, marks: [.cacheTag])
            #expect(FolderDescriber.checked(claim, for: tagged).regenerates == .yes, "\(place.rawValue)")
        }
    }

    @Test func aFolderThatLooksLikeAnUnknownProjectIsOnlyEverThat() throws {
        let zig = try #require(subjects.first { $0.row.id == "unknown-zig" }).subject
        #expect(FolderDescriber.byRules(zig).line == "Possibly a Zig project")
        let claim = FolderModelAnswer(id: "s1", owner: "Zig", explanation: "Source files and a build folder.",
                                      kind: "cache", regenerates: "yes", confidence: "high")
        let result = FolderDescriber.checked(claim, for: zig)
        #expect(result.line == "Possibly a Zig project" && result.kind == .unknown && result.regenerates == .unsure)
        #expect(result.explanation == "Source files and a build folder." && result.fromModel)
        #expect(result.suggestsProtection)
        var elixir = zig
        elixir.projectTools = ["Elixir"]
        #expect(FolderDescriber.byRules(elixir).line == "Possibly an Elixir project")
    }

    /// Three characters a token is on the careful side, so a batch that passes here has room for its answer.
    @Test func theLongestBatchesLeaveRoomForTheAnswer() throws {
        let limit = 4096 * 6 / 10
        let longest = try subjects.map(\.subject).sorted {
            try Self.length($0) > Self.length($1)
        }
        #expect(StorageAIEngine.estimatedTokens(StorageAIEngine.inputs(Array(longest.prefix(4)))) <= limit)
        let name = String(repeating: "n", count: 80)
        let full = FolderSubject(name: name, path: String(repeating: "p", count: 160), place: .unknownProject,
            children: Array(repeating: String(repeating: "c", count: 40), count: 8),
            types: Dictionary(uniqueKeysWithValues: (0..<7).map { ("ext\($0)xyz", 999_999) }),
            bytes: .max / 2, files: 999_999, daysUnchanged: 9_999, marks: Set(FolderMark.allCases),
            ownerCandidates: Array(repeating: name, count: 12), projectTools: Array(repeating: name, count: 8))
        #expect(StorageAIEngine.estimatedTokens(StorageAIEngine.inputs(Array(repeating: full, count: 3))) <= limit,
                "three folders with every field full, as sent below macOS 26.4")
    }

    private static func length(_ subject: FolderSubject) throws -> Int {
        try StorageAIEngine.describePrompt(StorageAIEngine.inputs([subject])).count
    }

    @Test func nothingSentNamesTheAccountOrAnAbsolutePath() throws {
        let prompt = try StorageAIEngine.describePrompt(StorageAIEngine.inputs(subjects.map(\.subject)))
        #expect(!prompt.contains("/Users/") && !prompt.contains(NSUserName() + "/"))
        #expect(!prompt.contains("\"identity\"") && !prompt.contains("\"listing\"") && !prompt.contains("bundleOwner"))
    }
}
