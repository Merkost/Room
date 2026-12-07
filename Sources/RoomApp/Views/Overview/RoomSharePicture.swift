import CoreTransferable
import ImageIO
import RoomCore
import SwiftUI
import UniformTypeIdentifiers

/// The export boundary. Only capacities and closed, application-defined categories can cross it.
nonisolated struct RoomSharePicture: Equatable, Sendable {
    let capacityBytes: Int64
    let freeBytes: Int64
    let kindBytes: [StorageKind: Int64]

    var usedBytes: Int64 { capacityBytes - freeBytes }
    var unmappedBytes: Int64 { usedBytes - kindBytes.values.reduce(0, +) }

    static func overview(capacity: RoomVolumeCapacity?, homeKinds: RoomHomeKinds?) -> Self? {
        guard let capacity else { return nil }
        var amounts: [StorageKind: Int64] = [:]
        var remaining = capacity.capacityBytes - capacity.freeBytes
        for (raw, gigabytes) in homeKinds?.kinds ?? [] {
            guard let kind = StorageKind(rawValue: raw),
                  let bytes = Int64(exactly: (gigabytes * 1e9).rounded()), bytes > 0 else { continue }
            guard bytes <= remaining else {
                // Inconsistent map totals cannot be drawn proportionally to the measured capacity.
                amounts.removeAll()
                break
            }
            amounts[kind, default: 0] += bytes
            remaining -= bytes
        }
        return Self(capacityBytes: capacity.capacityBytes, freeBytes: capacity.freeBytes, kindBytes: amounts)
    }

    var kindValues: [(String, Double)] {
        StorageKind.allCases.compactMap { kind in
            kindBytes[kind].map { (kind.rawValue, Double($0) / 1e9) }
        }
    }

    var legend: [RoomPlanRoom] {
        [.free] + kindValues.map { .kind($0.0) } + (unmappedBytes >= 50_000_000 ? [.notMapped] : [])
    }

    func title(_ room: RoomPlanRoom) -> String {
        switch room {
        case .free: "Free"
        case .notMapped: "Not scanned"
        case .kind(let raw): StorageKind(rawValue: raw).map { RoomOverviewFloorPlan.title($0.rawValue) } ?? "Other"
        }
    }
}

nonisolated struct RoomSharePicturePNG: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { $0.data }
            .suggestedFileName("Room.png")
    }

    @concurrent func saveNewFile(to url: URL) async throws {
        try Task.checkCancellation()
        try data.write(to: url, options: .withoutOverwriting)
    }

    @concurrent static func encode(_ image: CGImage) async -> Self? {
        guard !Task.isCancelled else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), !Task.isCancelled else { return nil }
        return Self(data: output as Data)
    }
}
