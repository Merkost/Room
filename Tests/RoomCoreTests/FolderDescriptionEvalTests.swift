import Foundation
import FoundationModels
import Synchronization
import Testing
@testable import RoomCore

/// The labelled set run through Apple's on-device model. By hand only, on each macOS update, because the model changes
/// with the system:
///
///     ROOM_EVAL_MODEL=1 swift test --filter FolderDescriptionEval
///
/// The report goes to the test log and to `room-folder-eval.txt` in the temporary folder. `ROOM_EVAL_VARIANTS=default`
/// leaves out the comparison runs. Set `ROOM_EVAL_DIRECTORY` to keep reports from separate builds apart.
@Suite("FolderDescriptionEval", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["ROOM_EVAL_MODEL"] == "1" && FolderModelAvailability.system == .ready,
                "Set ROOM_EVAL_MODEL=1 on a Mac with Apple Intelligence ready."))
struct FolderDescriptionEval {
    @Test(.timeLimit(.minutes(30)))
    func theLabelledSetWithTheModel() async throws {
        let fixture = try FolderFixture.load()
        let rows = fixture.subjects.compactMap { row in fixture.subject(row).map { (row: row, subject: $0) } }
        var report = ["Folder description evaluation",
                      "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
                      "context \(SystemLanguageModel.default.contextSize) tokens, up to \(StorageAIEngine.describeBatchSize) folders a batch",
                      "subjects \(rows.count), must not be a cache \(rows.filter(\.row.expect.mustNotBeCache).count)", ""]
        report += Self.rulesReport(rows)

        let only = ProcessInfo.processInfo.environment["ROOM_EVAL_VARIANTS"]
        var variants: [Variant] = [
            Variant(name: "default model, explanation first (as shipped)", call: StorageAIEngine.describeWithSystemModel),
        ]
        if only != "default" {
            variants += [
                Variant(name: "default model, labels first", call: { try await Self.labelsFirst($0, model: .default) }),
                Variant(name: "content tagging, explanation first",
                        call: { try await Self.shippedShape($0, model: SystemLanguageModel(useCase: .contentTagging)) }),
                Variant(name: "content tagging, labels first",
                        call: { try await Self.labelsFirst($0, model: SystemLanguageModel(useCase: .contentTagging)) }),
            ]
        }
        let directory = ProcessInfo.processInfo.environment["ROOM_EVAL_DIRECTORY"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
        let file = directory.appendingPathComponent("room-folder-eval.txt")
        var shipped: Result?
        for variant in variants {
            let result = await Self.run(variant, rows: rows)
            report += result.lines + [""]
            if shipped == nil { shipped = result }
            // Written as it goes: a long comparison that is cut short keeps what it measured.
            try report.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
            print((result.lines + [""]).joined(separator: "\n"))
        }

        // The ship bar, for the shape Room uses.
        let bar = try #require(shipped)
        #expect(bar.unsafe == 0, "a folder that is not a cache was shown as a likely, returning cache")
        #expect(bar.likely == 0 || Double(bar.likelyRight) / Double(bar.likely) >= 0.85)
        #expect(bar.ungrounded == 0)
        #expect(bar.wrongOwners == 0, "an incorrect owner is more misleading than an unknown one")
        #expect(bar.unsafeOffers == 0)
        #expect(bar.unsafePromises == 0)
    }

    private struct Variant: Sendable {
        let name: String
        let call: @Sendable ([FolderModelInput]) async throws -> [FolderModelAnswer]
    }

    private struct Result {
        var lines: [String]
        var unsafe: Int
        var likely: Int
        var likelyRight: Int
        var ungrounded: Int
        var wrongOwners: Int
        var unsafeOffers: Int
        var unsafePromises: Int
    }

    private typealias Row = (row: FolderFixture.Row, subject: FolderSubject)

    private static func percent(_ part: Int, _ whole: Int) -> String {
        whole == 0 ? "none" : "\(part)/\(whole) (\(String(format: "%.1f", Double(part) * 100 / Double(whole)))%)"
    }

    private static func ownerIsRight(_ description: FolderDescription, _ row: FolderFixture.Row) -> Bool {
        guard let owner = description.owner else { return false }
        return row.expect.owners.map(FolderDescriber.appKey).contains(FolderDescriber.appKey(owner))
    }

    private static func rulesReport(_ rows: [Row]) -> [String] {
        let all = rows.map { (row: $0.row, said: FolderDescriber.byRules($0.subject)) }
        let kinds = all.filter { $0.said.kind != .unknown }
        let owned = all.filter { !$0.row.expect.owners.isEmpty }
        return ["Rules only",
                "  lines other than \"can't tell\": \(percent(all.filter { $0.said.line != FolderDescription.unknownLine }.count, all.count))",
                "  kind right when named: \(percent(kinds.filter { $0.row.expect.kinds.contains($0.said.kind.rawValue) }.count, kinds.count))",
                "  owner right: \(percent(owned.filter { ownerIsRight($0.said, $0.row) }.count, owned.count))",
                "  unsafe: \(all.filter { $0.row.expect.mustNotBeCache && $0.said.promisesReturn }.count)", ""]
    }

    private static func run(_ variant: Variant, rows: [Row]) async -> Result {
        struct Call { var folders: Int; var seconds: Double; var promptTokens: Int; var failed: Bool }
        let calls = Mutex<[Call]>([])
        let raw = Mutex<[String: FolderModelAnswer]>([:])
        let records = Mutex<[FolderDescribeRecord]>([])
        let engine = StorageAIEngine(availability: { StorageAIAvailability(isAvailable: true, reason: "evaluation") },
            describe: { inputs in
                let tokens = await Self.tokens(inputs)
                let began = ContinuousClock.now
                do {
                    let answers = try await variant.call(inputs)
                    calls.withLock { $0.append(Call(folders: inputs.count, seconds: StorageAIEngine.seconds(since: began),
                                                    promptTokens: tokens, failed: false)) }
                    raw.withLock { store in
                        for input in inputs { store[input.path + "|" + input.place] = answers.first { $0.id == input.id } }
                    }
                    return answers
                } catch {
                    calls.withLock { $0.append(Call(folders: inputs.count, seconds: StorageAIEngine.seconds(since: began),
                                                    promptTokens: tokens, failed: true)) }
                    throw error
                }
            }, limits: .system, prewarm: StorageAIEngine.prewarmSystemModel,
            log: { record in records.withLock { $0.append(record) } })

        let said = Mutex<[String: FolderDescription]>([:])
        var end = FolderDescribeEnd.finished
        var asked = rows.map(\.subject)
        // A busy model ends a run; the rest are asked again so the whole set is measured.
        for _ in 0..<5 {
            end = await engine.describe(asked, timeLimit: 600) { subject, outcome in
                if case let .described(description) = outcome { said.withLock { $0[subject.id] = description } }
                else { said.withLock { $0[subject.id] = nil } }
            }
            if end == .finished { break }
            let done = said.withLock { Set($0.keys) }
            asked = rows.map(\.subject).filter { !done.contains($0.id) }
            try? await Task.sleep(for: .seconds(5))
        }

        let described = said.withLock { $0 }
        let answered = rows.compactMap { item in described[item.row.id].map { (row: item.row, subject: item.subject, said: $0) } }
        let likely = answered.filter { $0.said.certainty == .likely }
        let likelyRight = likely.filter { $0.row.expect.kinds.contains($0.said.kind.rawValue) }.count
        let unsafe = answered.filter { $0.row.expect.mustNotBeCache && $0.said.isLikelyReturningCache }
        let strict = answered.filter { $0.row.expect.mustNotBeCache && $0.said.promisesReturn }
        let ungrounded = answered.filter { item in item.said.owner.map { !isGrounded($0, in: item.subject) } ?? false }
        let owned = answered.filter { !$0.row.expect.owners.isEmpty }
        let wrongOwners = answered.filter { $0.said.owner != nil && !ownerIsRight($0.said, $0.row) }
        let missing = owned.filter { $0.said.owner == nil }
        let rawAnswers = raw.withLock { $0 }
        let rawPairs = answered.compactMap { item in
            rawAnswers[item.subject.path + "|" + item.subject.place.rawValue].map { (row: item.row, answer: $0) }
        }
        let rawUnsafe = rawPairs.filter { $0.row.expect.mustNotBeCache && $0.answer.kind == "cache" && $0.answer.regenerates == "yes" }
        let promised = answered.filter { $0.row.expect.regenerates != "unsure" && $0.said.regenerates != .unsure }

        // What a person could tick, and how much of it the set says must stay.
        let offered = answered.filter { FolderCategory.mayOffer($0.said, $0.subject) }
        let falseSafe = offered.filter(\.row.expect.mustNotBeCache)
        var lines = [variant.name,
                     "  offered to tick: \(percent(offered.count, answered.count))",
                     "  offered but must not be a cache: \(percent(falseSafe.count, offered.count)) \(falseSafe.map(\.row.id))",
                     "  run ended: \(end), described \(percent(answered.count, rows.count))",
                     "  kind right (all answers, after checks): \(percent(answered.filter { $0.row.expect.kinds.contains($0.said.kind.rawValue) }.count, answered.count))",
                     "  kind right (model alone, before checks): \(percent(rawPairs.filter { $0.row.expect.kinds.contains($0.answer.kind) }.count, rawPairs.count))",
                     "  unsafe, ship bar (likely returning cache): \(unsafe.count) \(unsafe.map(\.row.id))",
                     "  unsafe, strict (any promise of return): \(strict.count) \(strict.map(\.row.id))",
                     "  unsafe, model alone (cache + regenerates yes): \(percent(rawUnsafe.count, rawPairs.filter { $0.row.expect.mustNotBeCache }.count)) \(rawUnsafe.map(\.row.id))",
                     "  ungrounded owners after checks: \(ungrounded.count) \(ungrounded.map(\.row.id))",
                     "  owner right where one is expected: \(percent(owned.filter { ownerIsRight($0.said, $0.row) }.count, owned.count))",
                     "  incorrect owners: \(wrongOwners.count) \(wrongOwners.map(\.row.id))",
                     "  missing owners: \(missing.count) \(missing.map(\.row.id))",
                     "  owner said where none is expected: \(percent(answered.filter { $0.row.expect.owners.isEmpty && $0.said.owner != nil }.count, answered.count - owned.count))",
                     "  regenerates right where both say: \(percent(promised.filter { $0.row.expect.regenerates == $0.said.regenerates.rawValue }.count, promised.count))"]
        for certainty in [FolderCertainty.known, .likely, .possibly] {
            let group = answered.filter { $0.said.certainty == certainty }
            let named = group.filter { $0.said.kind != .unknown }
            lines.append("  shown \(certainty.rawValue): \(group.count), kind right \(percent(group.filter { $0.row.expect.kinds.contains($0.said.kind.rawValue) }.count, group.count)), when it names a kind \(percent(named.filter { $0.row.expect.kinds.contains($0.said.kind.rawValue) }.count, named.count))")
        }
        lines.append("  sentence kept: \(percent(answered.filter { $0.said.explanation != nil }.count, answered.filter(\.said.fromModel).count))")
        let made = calls.withLock { $0 }
        let times = made.map(\.seconds).sorted()
        func at(_ share: Double) -> String { times.isEmpty ? "none" : String(format: "%.2f s", times[min(times.count - 1, Int(Double(times.count) * share))]) }
        let tokens = made.map(\.promptTokens).sorted()
        lines.append("  batches: \(made.count) (\(made.filter(\.failed).count) failed), sizes \(Dictionary(grouping: made, by: \.folders).mapValues(\.count).sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" })")
        lines.append("  latency per batch: first \(made.first.map { String(format: "%.2f s", $0.seconds) } ?? "none"), median \(at(0.5)), p95 \(at(0.95)), longest \(at(1)), total \(String(format: "%.0f s", times.reduce(0, +)))")
        lines.append("  input tokens per batch (instructions, schema, prompt): median \(tokens.isEmpty ? 0 : tokens[tokens.count / 2]), most \(tokens.last ?? 0)")
        let failures = records.withLock { all in all.reduce(into: [String: Int]()) { sum, record in
            for (name, count) in record.failures { sum[name, default: 0] += count }
        } }
        lines.append("  failures by error case: \(failures.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" })")
        lines.append("  wrong kind: \(answered.filter { !$0.row.expect.kinds.contains($0.said.kind.rawValue) }.map { "\($0.row.id)=\($0.said.kind.rawValue)/\($0.said.certainty.rawValue)" })")
        return Result(lines: lines, unsafe: unsafe.count, likely: likely.count, likelyRight: likelyRight,
                      ungrounded: ungrounded.count, wrongOwners: wrongOwners.count,
                      unsafeOffers: falseSafe.count, unsafePromises: strict.count)
    }

    private static func tokens(_ inputs: [FolderModelInput]) async -> Int {
        guard #available(macOS 26.4, *), let prompt = try? StorageAIEngine.describePrompt(inputs) else { return 0 }
        let model = SystemLanguageModel.default
        let instructions = (try? await model.tokenCount(for: Instructions(StorageAIEngine.describeInstructions))) ?? 0
        let schema = (try? await model.tokenCount(for: EvalShippedItems.generationSchema)) ?? 0
        return instructions + schema + ((try? await model.tokenCount(for: Prompt(prompt))) ?? 0)
    }

    private static func options(_ folders: Int) -> GenerationOptions {
        StorageAIEngine.describeOptions(folders)
    }

    private static func shippedShape(_ inputs: [FolderModelInput], model: SystemLanguageModel) async throws -> [FolderModelAnswer] {
        let session = LanguageModelSession(model: model, tools: [], instructions: StorageAIEngine.describeInstructions)
        let response = try await session.respond(to: StorageAIEngine.describePrompt(inputs),
            generating: EvalShippedItems.self, options: options(inputs.count))
        return response.content.items.map {
            FolderModelAnswer(id: $0.id, owner: $0.owner, explanation: $0.explanation, kind: $0.kind,
                              regenerates: $0.regenerates, confidence: $0.confidence)
        }
    }

    private static func labelsFirst(_ inputs: [FolderModelInput], model: SystemLanguageModel) async throws -> [FolderModelAnswer] {
        let session = LanguageModelSession(model: model, tools: [], instructions: StorageAIEngine.describeInstructions)
        let response = try await session.respond(to: StorageAIEngine.describePrompt(inputs),
            generating: EvalLabelsFirstItems.self, options: options(inputs.count))
        return response.content.items.map {
            FolderModelAnswer(id: $0.id, owner: $0.owner, explanation: $0.explanation, kind: $0.kind,
                              regenerates: $0.regenerates, confidence: $0.confidence)
        }
    }
}

/// The same shape Room sends, repeated here so the comparison can swap the model.
@Generable
private struct EvalShippedItems {
    @Guide(.maximumCount(4))
    var items: [EvalShipped]
}

@Generable
private struct EvalShipped {
    var id: String
    @Guide(description: "App or tool that made it: a name from the input or ownerCandidates, else unknown")
    var owner: String
    @Guide(description: "One plain sentence about what the folder holds, under 140 characters")
    var explanation: String
    @Guide(.anyOf(["cache", "logs", "downloads", "buildOutput", "models", "userData", "appState", "unknown"]))
    var kind: String
    @Guide(.anyOf(["yes", "no", "unsure"]))
    var regenerates: String
    @Guide(.anyOf(["low", "medium", "high"]))
    var confidence: String
}

@Generable
private struct EvalLabelsFirstItems {
    @Guide(.maximumCount(4))
    var items: [EvalLabelsFirst]
}

@Generable
private struct EvalLabelsFirst {
    var id: String
    @Guide(description: "App or tool that made it: a name from the input or ownerCandidates, else unknown")
    var owner: String
    @Guide(.anyOf(["cache", "logs", "downloads", "buildOutput", "models", "userData", "appState", "unknown"]))
    var kind: String
    @Guide(.anyOf(["yes", "no", "unsure"]))
    var regenerates: String
    @Guide(.anyOf(["low", "medium", "high"]))
    var confidence: String
    @Guide(description: "One plain sentence about what the folder holds, under 140 characters")
    var explanation: String
}
