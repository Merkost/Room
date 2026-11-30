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
        guard let description, of(description).isJunk, !subject.isPartial else { return false }
        // Logs never come back and are still only records. Anything else has to be able to. A model store may hold
        // originals someone imported, so it has to be known to download again.
        guard description.kind == .logs || description.regenerates != .no else { return false }
        guard description.kind != .models || description.regenerates == .yes else { return false }
        guard subject.marks.isDisjoint(with: [.hasGit, .hasPersonalFiles, .mostlyDocuments, .hasApps]) else { return false }
        return !subject.marks.contains(.hasDatabase) || FolderDescriber.isCachePlace(subject)
    }
}
