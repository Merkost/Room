import Foundation

/// Disk Map's headline (nav-v3): "430 GB in your home", or "120 GB in Developer" one level in.
nonisolated struct RoomDiskMapWords: Equatable, Sendable {
    let headline: RoomHeadline
    let supporting: String

    static func isHome(_ url: URL) -> Bool {
        url.standardizedFileURL.path == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    }

    static func make(levelName: String, atRoot: Bool, rootIsHome: Bool, bytes: Int64, partial: Bool, folders: Int,
                     scannedAt: Date, now: Date) -> RoomDiskMapWords {
        let figure = partial ? RoomFormat.lowerBound(bytes) : RoomFormat.gb(bytes)
        let headline: RoomHeadline = atRoot && rootIsHome
            ? RoomHeadline(figure: figure, words: "in your home")
            : RoomHeadline(figure: figure, words: "in \(levelName)", masksWords: true)
        let count = folders == 1 ? "1 folder" : "\(folders) folders"
        let supporting = atRoot ? "\(count), scanned \(when(scannedAt, now: now))" : "\(count) inside"
        return RoomDiskMapWords(headline: headline, supporting: supporting)
    }

    /// While a map is made, or after it was stopped: the one counter on the screen. A nil `name` means Home.
    static func mapping(name: String?, stopped: Bool, measured: Int, total: Int?, files: Int, bytes: Int64,
                        hidden: Bool) -> RoomDiskMapWords {
        let headline: RoomHeadline = if stopped {
            .words("Scan stopped")
        } else if let name {
            RoomHeadline(figure: "Scanning", words: name, masksFigure: false, masksWords: true)
        } else {
            .words("Scanning your home folder")
        }
        let folders = total.map { "\(measured) of \($0) folders" }
        let counted = "\(files.formatted()) files"
        let parts: [String?] = stopped
            ? [folders.map { "\($0) scanned" }, hidden ? nil : "\(RoomFormat.gb(bytes)) so far"]
            : [folders, hidden ? nil : counted, hidden ? nil : "\(RoomFormat.gb(bytes)) so far"]
        let line = parts.compactMap { $0 }.joined(separator: " · ")
        return RoomDiskMapWords(headline: headline, supporting: line.isEmpty ? "Scanning folders" : line)
    }

    static func when(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "today" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 1 { return "yesterday" }
        if days < 7 { return "\(days) days ago" }
        return "on \(date.formatted(.dateTime.day().month(.wide)))"
    }
}
