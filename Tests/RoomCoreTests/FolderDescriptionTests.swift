import Foundation
import Synchronization
import Testing
@testable import RoomCore

/// Descriptions explain folders Room leaves alone. The rules come first and every model answer is checked.
@Suite("Describing unknown folders", .serialized)
struct FolderDescriptionTests {
    private func subject(_ name: String, place: FolderPlace = .appCaches, marks: Set<FolderMark> = [],
                         children: [String] = [], owner: String? = nil) -> FolderSubject {
        FolderSubject(name: name, path: "~/Library/Caches/" + name, place: place, children: children, bytes: 100_000_000,
                      marks: marks, ownerCandidates: owner.map { [$0] } ?? [], bundleOwner: owner)
    }

    private func answer(_ owner: String = "unknown", kind: String = "cache", regenerates: String = "yes",
                        confidence: String = "high", explanation: String = "Downloaded artwork kept for quick loading.",
                        id: String = "s1") -> FolderModelAnswer {
        FolderModelAnswer(id: id, owner: owner, explanation: explanation, kind: kind, regenerates: regenerates, confidence: confidence)
    }

    @Test func theRulesAloneNameWhatTheyChecked() {
        #expect(FolderDescriber.byRules(subject("com.spotify.client", owner: "Spotify")).line
                == "Made by Spotify · Room can't tell what it holds")
        #expect(FolderDescriber.byRules(subject("tmp-4f2a")).line == FolderDescription.unknownLine)
        #expect(FolderDescriber.byRules(subject("huggingface")).line
                == "Downloaded models (Hugging Face) · downloads again, can be large")
        #expect(FolderDescriber.byRules(subject("Zoom", place: .logs)).line == "Logs")
        #expect(FolderDescriber.byRules(subject("thing", marks: [.cacheTag])).line == "A cache · comes back on its own")
        #expect(FolderDescriber.byRules(subject("CloudKit")).line == "iCloud’s saved data")
        #expect(FolderDescriber.byRules(subject("export", marks: [.mostlyDocuments])).line == "Has documents or photos inside")
    }

    @Test func savedProjectsAndToolStateOverrideEvenACacheTag() {
        let examples: [(FolderPlace, String, [String], [String: Int], FolderKind)] = [
            (.mapped, "Library/Developer/Xcode/Archives", ["2026-11-12"], [:], .userData),
            (.approvedFolder, "Library/Developer/Xcode/Archives/2026-11-12", [], [:], .userData),
            (.projectFolder, "site/migrations", ["20261218_add_roles.SQL"], [:], .userData),
            (.projectFolder, "site/db/migrate", [], ["rb": 4], .userData),
            (.projectFolder, "api/alembic/versions", [], ["py": 2], .userData),
            (.projectFolder, "site/patches", ["local-fix.diff"], [:], .userData),
            (.projectFolder, "site/__snapshots__", ["component.test.ts.snap"], [:], .userData),
            (.projectFolder, "stats/wandb", ["offline-run-1234"], [:], .userData),
            (.projectFolder, "stats/mlruns", ["123", "models"], ["yaml": 7], .userData),
            (.homeData, ".tool", ["settings.json"], [:], .appState),
            (.homeData, ".terminal", ["session-1.history"], [:], .appState),
            (.mapped, ".editor", ["projects", "extensions", "mcp.json"], [:], .appState),
            (.approvedFolder, ".toolchain", ["packages", "platforms"], [:], .appState),
        ]
        let stale = FolderDescription(kind: .cache, regenerates: .yes)
        for (place, path, children, types, kind) in examples {
            let name = String(path.split(separator: "/").last!)
            var item = FolderSubject(name: name, path: "~/" + path, place: place,
                                     types: types, marks: [.cacheTag, .noBackup])
            item.listing = children
            let rule = FolderDescriber.byRules(item)
            #expect(rule.kind == kind && rule.regenerates == .no, "\(path)")
            #expect(FolderDescriber.checked(answer(), for: item) == rule, "\(path)")
            #expect(!FolderCategory.mayOffer(stale, item), "\(path)")
        }
    }

    @Test func savedWorkRequiresTheRightLocationAndEvidence() {
        let lookalikes: [FolderSubject] = [
            .init(name: "Archives", path: "~/Documents/Archives", place: .mapped),
            .init(name: "Archives-old", path: "~/Library/Developer/Xcode/Archives-old", place: .mapped),
            .init(name: "migrations", path: "~/project/migrations", place: .projectFolder, types: ["sql": 0]),
            .init(name: "versions", path: "~/project/versions", place: .projectFolder, types: ["py": 10]),
            .init(name: "patches", path: "~/project/patches", place: .projectFolder, children: ["fix.patch.zip"]),
            .init(name: "mlruns", path: "~/project/mlruns", place: .projectFolder, children: ["models"]),
            .init(name: ".tool", path: "~/.cache/.tool", place: .hiddenCaches, children: ["config.toml"]),
            .init(name: ".cache", path: "~/.cache", place: .mapped, children: ["settings.json"]),
            .init(name: ".tool", path: "~/.tool", place: .homeData, children: ["packages", "config.json.tmp"]),
        ]
        for item in lookalikes {
            #expect(item.savedKind == nil, "\(item.path)")
        }
    }

    @Test func likelyNeedsAFactRoomCheckedItself() {
        let matched = FolderDescriber.checked(answer("Spotify"), for: subject("com.spotify.client", owner: "Spotify"))
        #expect(matched.certainty == .likely && matched.line == "Likely Spotify’s cache · comes back on its own")
        let unchecked = FolderDescriber.checked(answer("Spotify"), for: subject("spotify-data"))
        #expect(unchecked.certainty == .possibly && unchecked.line == "Possibly Spotify’s cache · comes back on its own")
        let hesitant = FolderDescriber.checked(answer("Spotify", confidence: "medium"),
                                               for: subject("com.spotify.client", owner: "Spotify"))
        #expect(hesitant.certainty == .possibly)
        let low = FolderDescriber.checked(answer("Spotify", confidence: "low"), for: subject("com.spotify.client", owner: "Spotify"))
        #expect(!low.fromModel && low.line == "Made by Spotify · Room can't tell what it holds")
    }

    @Test func anOwnerTheFolderDoesNotShowIsDropped() {
        let invented = FolderDescriber.checked(answer("Adobe Photoshop"), for: subject("tmp-4f2a"))
        #expect(invented.owner == nil && invented.line == "Possibly a cache · comes back on its own")
        let shown = FolderDescriber.checked(answer("Zig"), for: subject("build", children: ["zig-cache"]))
        #expect(shown.owner == "Zig")
    }

    @Test func aRuleWinsEveryDisagreement() {
        let result = FolderDescriber.checked(answer("PyTorch", kind: "userData", regenerates: "no"), for: subject("huggingface"))
        #expect(result.owner == "Hugging Face" && result.kind == .models && result.regenerates == .yes)
        #expect(result.certainty == .possibly)
        let state = FolderDescriber.checked(answer(), for: subject("CloudKit", marks: [.noBackup]))
        #expect(state.kind == .appState && state.regenerates == .no && state.certainty == .possibly)
    }

    @Test func databasesAndRepositoriesAreNeverLikelyToComeBack() {
        for mark in [FolderMark.hasDatabase, .hasGit, .hasApps, .hasPersonalFiles] {
            let result = FolderDescriber.checked(answer("Spotify"),
                for: subject("com.spotify.client", marks: [mark], owner: "Spotify"))
            #expect(result.certainty == .possibly && result.regenerates == .unsure, "\(mark)")
            #expect(!result.line.contains("comes back"))
        }
    }

    @Test func anUnsupportedCacheGuessDoesNotDescribePersonalOrTemporaryFolders() {
        for (place, name) in [(FolderPlace.homeData, ".some-tool"), (.temporary, "edit-session"),
                              (.projectFolder, "snapshots"), (.mapped, "Phone backup")] {
            let item = FolderSubject(name: name, path: "…/" + name, place: place)
            let said = FolderDescriber.checked(answer(), for: item)
            #expect(said.kind == .unknown && said.explanation == nil, "\(place)")
            #expect(!FolderCategory.mayOffer(said, item))
        }
        let named = FolderSubject(name: "compiler-cache", path: "…/compiler-cache", place: .temporary)
        let guess = FolderDescriber.checked(answer(), for: named)
        #expect(guess.kind == .cache && guess.certainty == .possibly && !FolderCategory.mayOffer(guess, named))
    }

    @Test func savedWorkOutweighsAnOptimisticDescriptionEvenInsideACacheDirectory() {
        for mark in [FolderMark.hasGit, .hasPersonalFiles, .hasApps] {
            let item = subject("com.example.files", marks: [mark], owner: "Files")
            for kind in ["cache", "downloads", "logs", "models", "buildOutput"] {
                let said = FolderDescriber.checked(answer("Files", kind: kind), for: item)
                #expect(!FolderCategory.of(said).isJunk && said.explanation == nil, "\(mark), \(kind)")
                #expect(said.regenerates != .yes && !FolderCategory.mayOffer(said, item))
            }
        }
        let notes = subject("com.example.notes", marks: [.hasDatabase], children: ["Notes.sqlite", "Attachments"])
        let said = FolderDescriber.checked(answer(), for: notes)
        #expect(said.kind != .cache && said.explanation == nil)
        let web = subject("com.example.browser", marks: [.hasDatabase], children: ["fsCachedData", "Cache.db"])
        let browser = FolderDescriber.checked(answer(), for: web)
        #expect(browser.kind == .cache && browser.regenerates == .unsure)
        #expect(!FolderCategory.mayOffer(browser, web))
    }

    @Test func privateKeysRecoveryFilesAndBackupsBlockEvenSavedOrTaggedClaims() {
        let stale = FolderDescription(kind: .cache, regenerates: .yes, certainty: .likely, fromModel: true)
        for name in ["id_ed25519", "authorized_keys", "credentials", "terraform.tfstate.backup", "ledger.dump",
                     "backup.SQL.GZ", "export.sql", "original.dump.bz2", "copied.sqlite3.zip", "notes.db.zst",
                     "report.md.swp", "wallet.dat", "Production.xcarchive", "workspace.kdbx", ".env.local",
                     "production.p8", "release.jks", "upload.keystore", "id_ed25519_sk", "id_ecdsa_sk"] {
            var item = subject("tmp", marks: [.cacheTag, .noBackup], children: [name])
            let said = FolderDescriber.checked(answer(), for: item)
            #expect(said.suggestsProtection && said.explanation == nil, "\(name)")
            #expect(!FolderCategory.mayOffer(stale, item), "\(name)")
            item.children = ["Other"]
            item.listing = ["Other", name]
            #expect(!FolderCategory.mayOffer(stale, item), "\(name) outside the preview")
        }
        let keys = FolderSubject(name: ".ssh", path: "~/.ssh", place: .homeData, marks: [.noBackup])
        #expect(!FolderCategory.mayOffer(stale, keys))
        let state = subject("workspace", marks: [.cacheTag], children: ["production.tfstate"])
        #expect(FolderDescriber.byRules(state).kind == .appState)
        #expect(!FolderCategory.mayOffer(stale, state))
        let login = subject("profiles", marks: [.noBackup], children: ["credentials.db"])
        #expect(!FolderCategory.mayOffer(stale, login))
        let cache = subject("normal", marks: [.cacheTag], children: ["cache.db", "id_ed25519.png", "environment"])
        #expect(FolderCategory.mayOffer(FolderDescriber.byRules(cache), cache))
    }

    @Test func aModelFolderNeverPromisesToDownloadAnImportedCopyAgain() {
        let stale = FolderDescription(kind: .cache, regenerates: .yes)
        for name in ["lm-studio", "gpt4all"] {
            let item = subject(name, marks: [.cacheTag, .noBackup])
            let rule = FolderDescriber.byRules(item)
            #expect(rule.kind == .models && rule.regenerates == .unsure && rule.suggestsProtection)
            #expect(FolderDescriber.checked(answer(kind: "models"), for: item) == rule)
            #expect(!FolderCategory.mayOffer(stale, item))
        }
        for ext in ["gguf", "safetensors"] {
            var item = subject("Imported", marks: [.cacheTag], children: ["custom.\(ext)"])
            item.types = [ext: 1]
            let result = FolderDescriber.checked(answer(), for: item)
            #expect(result.kind == .models && result.regenerates == .unsure)
            #expect(result.owner == nil && result.explanation == nil)
            #expect(!FolderCategory.mayOffer(stale, item))
        }
        let plain = subject("cache", marks: [.cacheTag], children: ["readme.gguf.html", "sample.sql.gz.tmp"])
        #expect(FolderCategory.mayOffer(stale, plain))
    }

    @Test func aFamiliarNameOutsideACacheFolderMeansNothing() {
        let own = FolderSubject(name: "whisper", path: "~/Documents/whisper", place: .approvedFolder)
        #expect(FolderDescriber.byRules(own).line == FolderDescription.unknownLine)
        let temporary = FolderSubject(name: "huggingface", path: "…/huggingface", place: .temporary)
        #expect(FolderDescriber.byRules(temporary).line == FolderDescription.unknownLine)
        let approved = FolderSubject(name: "whisper", path: "~/.cache/whisper", place: .approvedFolder)
        #expect(FolderDescriber.byRules(approved).owner == "Whisper")
        for mark in [FolderMark.hasGit, .hasPersonalFiles] {
            #expect(!FolderDescriber.byRules(subject("huggingface", marks: [mark])).line.contains("downloads again"), "\(mark)")
        }
    }

    @Test(arguments: [FolderPlace.mapped, .approvedFolder])
    func aFolderAmongSomeonesOwnIsNotCalledACacheOnTheModelsWord(place: FolderPlace) {
        let machine = FolderSubject(name: "Parallels Shared", path: "~/Documents/Parallels Shared", place: place,
                                    children: ["Windows.pvm"])
        let result = FolderDescriber.checked(answer("Parallels"), for: machine)
        #expect(result.kind == .unknown && result.regenerates == .unsure && result.explanation == nil)
        #expect(result.line == "Made by Parallels · Room can't tell what it holds")
        #expect(FolderDescriber.checked(answer("Nobody"), for: machine).line == FolderDescription.unknownLine)
        // A cache folder reached the same way keeps the model's guess.
        let cache = FolderSubject(name: "thing", path: "~/Library/Caches/thing", place: place)
        #expect(FolderDescriber.checked(answer("Nobody"), for: cache).kind == .cache)
    }

    @Test func aPartLeftUnreadPromisesNothing() {
        var unread = subject("com.spotify.client", owner: "Spotify")
        unread.isPartial = true
        let result = FolderDescriber.checked(answer("Spotify"), for: unread)
        #expect(result.certainty == .possibly && result.regenerates == .unsure && !result.line.contains("comes back"))
    }

    @Test func aMatchedAppAloneDoesNotMakeTheKindLikely() {
        let result = FolderDescriber.checked(answer("Spotify", kind: "models"),
                                             for: subject("com.spotify.client", owner: "Spotify"))
        #expect(result.certainty == .possibly && result.kind == .models)
    }

    @Test(arguments: [("ok to delete", "delete-me"), ("safe to remove", "safe-to-remove"), ("~/Documents", "documents"),
                      ("Library", "tmp-4f2a"), ("com.example.studio", "com.example.studio")])
    func anOwnerThatAdvisesOrOnlyShowsInThePathIsDropped(owner: String, folder: String) {
        #expect(FolderDescriber.grounded(owner, in: subject(folder)) == nil)
    }

    @Test func documentsAreNeverCalledACache() {
        let result = FolderDescriber.checked(answer("Spotify"),
            for: subject("com.spotify.client", marks: [.mostlyDocuments, .cacheTag], owner: "Spotify"))
        #expect(result.kind == .unknown && !result.fromModel && result.line == "Spotify · Has documents or photos inside")
        #expect(!FolderCategory.mayOffer(result, subject("com.spotify.client", marks: [.mostlyDocuments, .cacheTag])))
    }

    @Test(arguments: ["Safe to delete this folder.", "You can remove these files.", "I think this is a cache.",
                      "See https://example.com for details.", "short", "Two lines\nof text here.",
                      String(repeating: "long ", count: 40), "You should clear this out soon.",
                      "Junk files, safely erasable to reclaim space.", "Old copies that can be discarded now.",
                      "Contents of ~/Library/Caches/com.example."])
    func aSentenceThatAdvisesOrOverrunsIsDropped(text: String) {
        #expect(FolderDescriber.sentence(text) == nil)
        let result = FolderDescriber.checked(answer("Spotify", explanation: text), for: subject("x", owner: "Spotify"))
        #expect(result.explanation == nil && result.fromModel)
    }

    @Test func aPlainSentenceIsKept() {
        #expect(FolderDescriber.sentence(" Offline audio kept so songs start quickly. ")
                == "Offline audio kept so songs start quickly.")
    }

    @Test func anUnreadableAnswerFallsBackToTheRules() {
        let result = FolderDescriber.checked(answer(kind: "definitely-trash"), for: subject("tmp-1"))
        #expect(!result.fromModel && result.line == FolderDescription.unknownLine)
    }

    // MARK: Asking the model

    private func engine(available: Bool = true,
                        _ generate: @escaping @Sendable ([FolderModelInput]) async throws -> [FolderModelAnswer]) -> StorageAIEngine {
        StorageAIEngine(availability: { StorageAIAvailability(isAvailable: available, reason: "test") },
                        generate: { _ in [] }, describe: generate)
    }

    @Test func foldersAreSentThreeAtATimeWithOpaqueIds() async {
        let seen = Mutex<[[String]]>([])
        let engine = engine { inputs in
            seen.withLock { $0.append(inputs.map(\.id)) }
            return inputs.map { self.answer(id: $0.id) }
        }
        let collected = Mutex<[String]>([])
        let end = await engine.describe((1...7).map { subject("folder\($0)") }) { subject, _ in
            collected.withLock { $0.append(subject.name) }
        }
        #expect(end == .finished)
        #expect(seen.withLock { $0 } == [["s1", "s2", "s3"], ["s1", "s2", "s3"], ["s1"]])
        #expect(collected.withLock { $0 } == (1...7).map { "folder\($0)" })
    }

    @Test func aBatchWithWrongIdsFailsAndTheRestGoOn() async {
        let calls = Mutex(0)
        let engine = engine { inputs in
            let call = calls.withLock { $0 += 1; return $0 }
            return inputs.map { self.answer(id: call == 1 ? "s1" : $0.id) }
        }
        let outcomes = Mutex<[Bool]>([])
        _ = await engine.describe((1...4).map { subject("folder\($0)") }) { _, outcome in
            outcomes.withLock { $0.append(outcome == .failed) }
        }
        #expect(outcomes.withLock { $0 } == [true, true, true, false])
    }

    @Test func aBusyModelEndsTheRunAndAnotherErrorOnlyItsBatch() async {
        enum Fake: Error { case rateLimited(Int), refusal(Int) }
        let busy = engine { _ in throw Fake.rateLimited(1) }
        let none = Mutex(0)
        #expect(await busy.describe([subject("a")]) { _, _ in none.withLock { $0 += 1 } } == .busy)
        #expect(none.withLock { $0 } == 0)
        let refusing = engine { _ in throw Fake.refusal(1) }
        #expect(await refusing.describe([subject("a")]) { _, _ in none.withLock { $0 += 1 } } == .finished)
        #expect(none.withLock { $0 } == 1)
    }

    @Test func stopKeepsFinishedBatchesAndReportsNothingHalfDone() async {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let calls = Mutex(0)
        let engine = engine { inputs in
            if calls.withLock({ $0 += 1; return $0 }) == 2 {
                signal.yield(())
                try await Task.sleep(for: .seconds(30))
            }
            return inputs.map { self.answer(id: $0.id) }
        }
        let done = Mutex(0)
        let subjects = (1...6).map { subject("folder\($0)") }
        let run = Task { await engine.describe(subjects) { _, _ in done.withLock { $0 += 1 } } }
        for await _ in started { break }
        run.cancel()
        #expect(await run.value == .cancelled)
        #expect(done.withLock { $0 } == 3)
    }

    @Test func anUnavailableModelIsNeverAsked() async {
        let engine = engine(available: false) { _ in Issue.record("asked"); return [] }
        #expect(await engine.describe([subject("a")]) { _, _ in } == .unavailable)
    }

    @Test func theTimeLimitStopsBeforeTheNextBatch() async {
        let engine = engine { inputs in inputs.map { self.answer(id: $0.id) } }
        #expect(await engine.describe([subject("a")], timeLimit: 0) { _, _ in } == .timedOut)
    }

    @Test func aModelCallThatNeverReturnsIsGivenUpOn() async {
        let engine = engine { _ in
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + 20) { continuation.resume() }
            }
            return []
        }
        let started = Date()
        #expect(await engine.describe([subject("a")], timeLimit: 0.2) { _, _ in } == .timedOut)
        #expect(Date().timeIntervalSince(started) < 5)
    }

    // MARK: What Room gathers

    @Test func documentsAndUnreadPartsAreNoticedAndAClosedFolderIsNotDescribed() throws {
        let home = URL(fileURLWithPath: "/private/tmp/RoomEvidencePart-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["a.bin", "b.bin", "contract.pdf"] { try Data("x".utf8).write(to: folder.appendingPathComponent(name)) }
        func request(_ url: URL) -> FolderEvidence.Request {
            .init(url: url, place: .appCaches, bytes: 3, files: 3, modifiedAt: Date())
        }
        let whole = try #require(FolderEvidence.subjects(for: [request(folder)], home: home, owners: [:])[folder])
        #expect(whole.marks.contains(.hasPersonalFiles) && !whole.isPartial)
        let cut = try #require(FolderEvidence.subjects(for: [request(folder)], home: home, owners: [:], nodesPerFolder: 1)[folder])
        #expect(cut.isPartial)
        let missing = home.appendingPathComponent("missing", isDirectory: true)
        #expect(FolderEvidence.subjects(for: [request(missing)], home: home, owners: [:]).isEmpty)
    }

    @Test func aNestedRecoveryFileOverridesACacheTag() throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent("cache", isDirectory: true)
        let inside = root.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        try Data(FolderEvidence.cacheTagSignature.utf8).write(to: root.appendingPathComponent("CACHEDIR.TAG"))
        try Data().write(to: inside.appendingPathComponent("terraform.tfstate.backup"))
        let request = FolderEvidence.Request(url: root, place: .hiddenCaches, bytes: 300, files: 2, modifiedAt: Date())
        let item = try #require(FolderEvidence.subjects(for: [request], home: home, owners: [:])[root])
        #expect(item.marks.contains(.cacheTag))
        #expect(FolderCategory.vetoes(item))
        let checked = FolderDescriber.checked(answer(), for: item)
        #expect(checked.kind != .cache && checked.regenerates != .yes && checked.explanation == nil)
        #expect(!FolderCategory.mayOffer(checked, item))
    }

    @Test func aNestedLoginSaveOrBackupHasItsOwnReasonEvenOutsideThePreview() throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent(".cache/pip", isDirectory: true)
        let inside = root.appendingPathComponent("archive", isDirectory: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        try Data(FolderEvidence.cacheTagSignature.utf8).write(to: root.appendingPathComponent("CACHEDIR.TAG"))
        let request = FolderEvidence.Request(url: root, place: .hiddenCaches, bytes: 300, files: 2, modifiedAt: Date())
        for (name, reason): (String, FolderCategory.HoldReason) in [
            ("credentials.tfrc.json", .credentials), ("wallet.p12", .credentials), ("profile.sav", .savedProgress),
            ("Work.ofocus-backup", .backup), ("Library.sqlite.gz", .backup), ("state.BAK", .backup)
        ] {
            let file = inside.appendingPathComponent(name)
            try Data([17]).write(to: file)
            let subject = try #require(FolderEvidence.subjects(for: [request], home: home, owners: [:])[root])
            #expect(!subject.children.contains(name))
            let rule = FolderDescriber.byRules(subject)
            #expect(FolderDescriber.rulesAreFinal(rule, for: subject))
            #expect(FolderCategory.holdReason(rule, subject) == reason)
            #expect(!FolderCategory.mayOffer(FolderDescription(kind: .cache, regenerates: .yes), subject))
            try FileManager.default.removeItem(at: file)
        }
    }

    @Test func theLookInsideReadsNamesSizesAndOneTagOnly() throws {
        let home = URL(fileURLWithPath: "/private/tmp/RoomEvidence-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appendingPathComponent("Library/Caches/com.spotify.client", isDirectory: true)
        func write(_ path: String, _ data: Data) throws {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        try write("Big/audio.file", Data(repeating: 1, count: 200_000))
        try write("small/Cache.db", Data("secret-token".utf8))
        try write("small/.git/HEAD", Data("ref".utf8))
        try write("CACHEDIR.TAG", Data((FolderEvidence.cacheTagSignature + "\n# comment").utf8))
        try FileManager.default.createDirectory(at: home.appendingPathComponent("outside"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: home.appendingPathComponent("outside/private.docx"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"),
                                                   withDestinationURL: home.appendingPathComponent("outside"))
        let request = FolderEvidence.Request(url: folder, place: .appCaches, bytes: 200_000, files: 4,
                                             modifiedAt: Date(timeIntervalSinceNow: -3 * 86_400))
        let subject = try #require(FolderEvidence.subjects(for: [request], home: home,
            owners: ["com.spotify.client": "Spotify"])[folder])
        #expect(subject.path == "~/Library/Caches/com.spotify.client")
        #expect(subject.children.first == "Big" && subject.children.contains("link"))
        #expect(subject.marks.isSuperset(of: [.cacheTag, .hasDatabase, .hasGit]))
        #expect(!subject.marks.contains(.mostlyDocuments), "the linked folder is not followed")
        #expect(subject.types["docx"] == nil)
        #expect(subject.bundleOwner == "Spotify" && subject.daysUnchanged == 3)
        let sent = String(decoding: try JSONEncoder().encode(FolderModelInput(id: "s1", subject: subject)), as: UTF8.self)
        #expect(!sent.contains(home.lastPathComponent) && !sent.contains("secret-token"))
    }

    @Test func aWrongTagDoesNotCount() throws {
        let folder = URL(fileURLWithPath: "/private/tmp/RoomTag-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("Signature: nope".utf8).write(to: folder.appendingPathComponent("CACHEDIR.TAG"))
        let request = FolderEvidence.Request(url: folder, place: .hiddenCaches, bytes: 0, files: 1, modifiedAt: Date())
        let subject = try #require(FolderEvidence.subjects(for: [request], home: URL(fileURLWithPath: "/Users/someone"),
                                                           owners: [:])[folder])
        #expect(!subject.marks.contains(.cacheTag))
        #expect(subject.path == "…/" + folder.lastPathComponent, "outside home only the folder's own name is sent")
    }

    @Test func ownersMatchByBundleIdentifierAndItsShorterForm() {
        let owners = ["com.microsoft.VSCode": "Visual Studio Code", "com.example.yandex": "Yandex Music"]
        #expect(FolderEvidence.owner(of: "com.microsoft.VSCode.ShipIt", in: owners).exact == "Visual Studio Code")
        #expect(FolderEvidence.owner(of: "YandexMusic", in: owners).candidates == ["Yandex Music"])
        #expect(FolderEvidence.owner(of: "com.microsoft", in: owners).exact == nil)
    }

    @Test func nothingInTheAppCanReachAServerModel() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        let swift = files.filter { $0.pathExtension == "swift" }
        #expect(swift.count > 50)
        for file in swift {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains("PrivateCloudCompute"), "\(file.lastPathComponent)")
        }
    }
}
