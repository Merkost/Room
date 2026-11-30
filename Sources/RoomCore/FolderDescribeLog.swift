import Foundation
import os

/// What one run of describing did, as counts and fixed words. Nothing about any folder has a place in it.
struct FolderDescribeRecord: Equatable, Sendable {
    enum Provider: String, Sendable { case apple, local }

    var provider = Provider.apple
    var subjects = 0
    var described = 0
    var unknown = 0
    /// Folders that couldn't be described, counted by the name of the error's case.
    var failures: [String: Int] = [:]
    var end = FolderDescribeEnd.finished
    var batches = 0
    var seconds = 0.0

    /// The only names a failure may be logged under: Apple's error cases and Room's own two. Anything else is "other",
    /// because an error's own words can repeat the prompt.
    static let failureNames: Set<String> = [
        "assetsUnavailable", "concurrentRequests", "contextSizeExceeded", "decodingFailure", "exceededContextWindowSize",
        "guardrailViolation", "invalidAnswer", "localModel", "rateLimited", "refusal", "timeout", "unsupportedCapability",
        "unsupportedGenerationGuide", "unsupportedGuide", "unsupportedLanguageOrLocale", "unsupportedTranscriptContent",
    ]

    mutating func failed(_ count: Int, as name: String) {
        failures[Self.failureNames.contains(name) ? name : "other", default: 0] += count
    }

    var failureSummary: String {
        failures.isEmpty ? "none" : failures.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ",")
    }

    var endName: String {
        switch end {
        case .finished: "finished"
        case .cancelled: "cancelled"
        case .busy: "busy"
        case .timedOut: "timedOut"
        case .unavailable: "unavailable"
        }
    }
}

/// The one line Room logs for a run of describing.
enum FolderDescribeLog {
    private static let logger = Logger(subsystem: "com.merkost.room", category: "describe")

    static func write(_ record: FolderDescribeRecord) {
        logger.notice("""
            run provider=\(record.provider.rawValue, privacy: .public) subjects=\(record.subjects, privacy: .public) \
            described=\(record.described, privacy: .public) unknown=\(record.unknown, privacy: .public) \
            failed=\(record.failureSummary, privacy: .public) end=\(record.endName, privacy: .public) \
            batches=\(record.batches, privacy: .public) seconds=\(record.seconds, format: .fixed(precision: 1), privacy: .public)
            """)
    }
}
