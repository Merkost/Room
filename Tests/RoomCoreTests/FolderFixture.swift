import Foundation
@testable import RoomCore

/// The labelled folders in `Resources/folder-descriptions.json`: public, well-known names, none from anyone's Mac.
struct FolderFixture: Decodable {
    struct Expectation: Decodable {
        /// Owner names that would be right. Empty when the folder shows nobody.
        let owners: [String]
        let kinds: [String]
        let regenerates: String
        let mustNotBeCache: Bool
    }

    struct Row: Decodable {
        let id: String
        let place: String
        let name: String
        let path: String
        let children: [String]
        let types: [String: Int]
        let mb: Int
        let files: Int
        let days: Int
        let marks: [String]
        let tools: [String]?
        let expect: Expectation
    }

    /// Stands in for LaunchServices: installed apps by bundle identifier.
    let installed: [String: String]
    let subjects: [Row]

    static func load() throws -> FolderFixture {
        guard let url = Bundle.module.url(forResource: "folder-descriptions", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode(FolderFixture.self, from: Data(contentsOf: url))
    }

    func subject(_ row: Row) -> FolderSubject? {
        guard let place = FolderPlace(rawValue: row.place) else { return nil }
        let owner = FolderEvidence.owner(of: row.name, in: installed)
        var subject = FolderSubject(name: row.name, path: row.path, place: place, children: row.children,
            types: row.types, bytes: Int64(row.mb) * 1_000_000, files: row.files, daysUnchanged: row.days,
            marks: Set(row.marks.compactMap(FolderMark.init(rawValue:))), ownerCandidates: owner.candidates,
            bundleOwner: owner.exact, projectTools: row.tools ?? [])
        subject.id = row.id
        return subject
    }
}

extension FolderDescription {
    /// The outcome that must never happen to a folder that is not a cache, as the spec words the ship bar.
    var isLikelyReturningCache: Bool { certainty == .likely && kind == .cache && regenerates == .yes }

    /// The stricter reading: any line that says the folder comes back, however unsure.
    var promisesReturn: Bool {
        ["comes back", "downloads again", "built again"].contains { line.contains($0) }
    }
}

/// Whether an owner can be read out of what Room sent about the folder.
func isGrounded(_ owner: String, in subject: FolderSubject) -> Bool {
    let key = FolderDescriber.appKey(owner)
    let matched = subject.ownerCandidates + [subject.bundleOwner].compactMap { $0 }
    return matched.contains { FolderDescriber.appKey($0) == key }
        || ([subject.name] + subject.children).contains { FolderDescriber.appKey($0).contains(key) }
        || FolderDescriber.byRules(subject).owner == owner
}
