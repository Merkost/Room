/// The group a folder Room has no cleanup rule for is listed under, and whether a person may tick it there.
/// A group is never permission by itself: nothing here is ticked for anyone, and a move is still reviewed.
public enum FolderCategory: String, CaseIterable, Sendable {
    /// `installers` is not a kind a description gives: `OldInstallerFinder` finds those by name and age.
    case installers, cache, logs, buildOutput, downloads, models, appData, yourFiles, unknown

    public var title: String {
        switch self {
        case .installers: "Old installers"
        case .cache: "Other caches"
        case .logs: "Logs"
        case .buildOutput: "Build output"
        case .downloads: "Downloads"
        case .models: "Models"
        case .appData: "App data"
        case .yourFiles: "Your files"
        case .unknown: "Not identified"
        }
    }

    /// Whether this group holds things that are made or fetched again, or are only records.
    public var isJunk: Bool {
        switch self {
        case .installers, .cache, .logs, .buildOutput, .downloads, .models: true
        case .appData, .yourFiles, .unknown: false
        }
    }

    public static func of(_ description: FolderDescription?) -> FolderCategory {
        guard let description else { return .unknown }
        if description.marksDocuments || description.project != nil { return .yourFiles }
        return switch description.kind {
        case .cache: .cache
        case .logs: .logs
        case .buildOutput: .buildOutput
        case .downloads: .downloads
        case .models: .models
        case .appState: .appData
        case .userData: .yourFiles
        case .unknown: .unknown
        }
    }

    /// Whether the person may tick this folder. Anything that points at someone's work or an app's state says no,
    /// whatever the words are.
    public static func mayOffer(_ description: FolderDescription?, _ subject: FolderSubject) -> Bool {
        guard let description, of(description).isJunk else { return false }
        // Logs never come back and are still only records, so they are offered from the logs folder alone: elsewhere a
        // model calling a database "logs" would be enough. Anything else has to come back, not merely be able to:
        // `unsure` is what a description is left with when nothing Room checked backs the model's "yes".
        guard description.kind == .logs ? FolderDescriber.isLogsPlace(subject) : description.regenerates == .yes
        else { return false }
        return !vetoes(subject)
    }

    /// What on disk withdraws a tick whatever the words said. Asked at the check and again just before a move.
    public static func vetoes(_ subject: FolderSubject) -> Bool {
        guard !subject.isPartial, subject.place != .unknownProject,
              subject.marks.isDisjoint(with: [.hasGit, .hasPersonalFiles, .mostlyDocuments, .hasApps, .hasOtherDatabase, .hasModelFiles]),
              !FolderDescriber.readsAsInstruction(subject) else { return true }
        // A previously valid tick can outlive the tag or the location that supported it.
        guard FolderDescriber.isLogsPlace(subject) || FolderDescriber.mayComeBack(subject) else { return true }
        let rule = FolderDescriber.byRules(subject)
        // Logs are offered specifically because they are records, even when the rule says they will not return.
        return rule.kind != .logs && rule.suggestsProtection
    }
}
