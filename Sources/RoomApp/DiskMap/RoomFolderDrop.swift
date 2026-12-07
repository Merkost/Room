import Darwin
import Foundation
import Observation
import RoomCore

nonisolated enum RoomFolderDrop {
    enum Refusal: Error, Equatable, Sendable {
        case notFolder, multiple, unreadable, busy, readAccess, renewAccess

        var message: String {
            switch self {
            case .notFolder: "Drop a folder to map it."
            case .multiple: "Drop one folder at a time."
            case .unreadable: "Room couldn’t read that folder."
            case .busy: "Finish the current task, then try again."
            case .readAccess: "Room couldn’t get read access to that folder."
            case .renewAccess: "Renew or remove that folder’s access in Settings."
            }
        }
    }

    @concurrent static func validate(_ urls: [URL], checksReadability: Bool = true) async -> Result<URL, Refusal> {
        guard urls.count <= 1 else { return .failure(.multiple) }
        guard let url = urls.first, url.isFileURL else { return .failure(.notFolder) }
        guard !Task.isCancelled else { return .failure(.unreadable) }
        return (try? withoutDatalessMaterialization { () -> Result<URL, Refusal> in
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return .failure(.unreadable) }
            guard info.st_mode & S_IFMT == S_IFDIR else { return .failure(.notFolder) }
            guard info.st_flags & UInt32(SF_DATALESS) == 0 else { return .failure(.unreadable) }
            let values = try url.resourceValues(forKeys: [.isPackageKey])
            guard values.isPackage != true else { return .failure(.notFolder) }
            if checksReadability {
                guard access(url.path, R_OK | X_OK) == 0 else { return .failure(.unreadable) }
                let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard descriptor >= 0 else { return .failure(.unreadable) }
                close(descriptor)
            }
            return .success(url)
        }) ?? .failure(.unreadable)
    }
}

/// Launch Services can hand over a folder before the SwiftUI window has appeared.
@Observable final class RoomDockFolderDelivery {
    private(set) var pending: [URL]?

    func receive(_ urls: [URL]) {
        // The Dock starts the security scope before delivering its open event.
        pending?.forEach { $0.stopAccessingSecurityScopedResource() }
        pending = urls
    }

    func take() -> [URL]? {
        defer { pending = nil }
        return pending
    }
}
