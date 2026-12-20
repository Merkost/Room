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

    /// The reason for leaving a folder is also the decision. Keep the checks that
    /// can be repeated before a move independent of any saved description.
    package enum HoldReason: Equatable, Sendable {
        case partial, project, personalFiles, credentials, savedProgress, backup, apps, database, models, system, appData
        case unidentified, outsideLogs, uncertain
    }

    public static func mayOffer(_ description: FolderDescription?, _ subject: FolderSubject) -> Bool {
        holdReason(description, subject) == nil
    }

    package static func holdReason(_ description: FolderDescription?, _ subject: FolderSubject) -> HoldReason? {
        if let reason = diskHold(subject) { return reason }
        guard let description else { return .unidentified }
        switch of(description) {
        case .yourFiles: return description.project == nil ? .personalFiles : .project
        case .appData: return .appData
        case .unknown: return .unidentified
        case .logs: return FolderDescriber.isLogsPlace(subject) ? nil : .outsideLogs
        case .models where description.regenerates != .yes: return .models
        default: return description.regenerates == .yes ? nil : .uncertain
        }
    }

    public static func vetoes(_ subject: FolderSubject) -> Bool { diskHold(subject) != nil }

    private static func diskHold(_ subject: FolderSubject) -> HoldReason? {
        if subject.isPartial { return .partial }
        if subject.marks.contains(.hasCredentials) { return .credentials }
        if subject.marks.contains(.hasSavedProgress) { return .savedProgress }
        if subject.marks.contains(.hasBackups) { return .backup }
        if subject.place == .unknownProject || subject.marks.contains(.hasGit) { return .project }
        if !subject.marks.isDisjoint(with: [.hasPersonalFiles, .mostlyDocuments, .hasProjectFiles]) { return .personalFiles }
        if subject.marks.contains(.hasApps) { return .apps }
        if subject.marks.contains(.hasOtherDatabase) { return .database }
        if subject.marks.contains(.hasModelFiles) { return .models }
        if FolderDescriber.readsAsInstruction(subject) { return .unidentified }

        let rule = FolderDescriber.byRules(subject)
        if rule.kind == .userData { return .personalFiles }
        if rule.kind == .appState { return .appData }
        if rule.kind == .models && rule.regenerates != .yes { return .models }
        // Logs are records that cannot be recreated. Only the actual logs location qualifies.
        if rule.kind == .logs && FolderDescriber.isLogsPlace(subject) { return nil }
        if subject.name.lowercased().hasPrefix("com.apple.") { return .system }
        if rule.kind == .unknown && subject.hasOnlyUnidentifiedFiles { return .unidentified }
        if subject.recognizedLayout != nil { return .uncertain }
        if !FolderDescriber.mayComeBack(subject) {
            return subject.marks.contains(.hasDatabase) ? .database : .uncertain
        }
        return rule.suggestsProtection ? .uncertain : nil
    }
}
