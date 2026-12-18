import Foundation
import RoomCore

/// The four reads behind "Scan everything". Each one is the same call its own screen makes.
extension RoomScanEverything {
    static func sources(cache: RoomViewModel, insights: RoomInsightsModel,
                        developer: RoomDeveloperModel) -> [Part: Source] {
        [.caches: caches(cache), .disk: disk(insights), .developer: self.developer(developer),
         .memory: memory(insights)]
    }

    private static func caches(_ model: RoomViewModel) -> Source {
        Source(unavailable: {
            #if ROOM_APP_STORE
            if model.approvedStoreFolderCount == 0 { return "Choose a folder in Clean Up" }
            #endif
            return model.isScanning || model.canScan ? nil : "Busy right now"
        }, start: model.scan, stop: model.cancelScan, read: { _ in
            let counted = model.scanLocationCount > 0
            let unreadable = model.measuredSourceCount > 0 && model.readableSourceCount == 0
            return Reading(
                running: model.isScanning, finished: model.hasReport,
                problem: model.isPartialScan ? "Scan incomplete" : !model.isScanning && model.hasReport && unreadable ? "Couldn’t read" : nil,
                fraction: counted ? Double(model.scannedLocationCount) / Double(model.scanLocationCount) : nil,
                detail: counted ? "\(model.scannedLocationCount) of \(model.scanLocationCount) places" : "Finding places",
                figure: model.clearableBytes > 0 ? "\(RoomFormat.gb(model.clearableBytes)) could go" : "All clear")
        }, needsAccess: {
            #if ROOM_APP_STORE
            model.approvedStoreFolderCount == 0
            #else
            false
            #endif
        })
    }

    private static func disk(_ insights: RoomInsightsModel) -> Source {
        Source(unavailable: {
            if insights.isScanningDisk { return insights.isMappingHome ? nil : "Scanning another folder" }
            return insights.canChooseDiskLocation ? nil : "Busy right now"
        }, start: { if !insights.isScanningDisk { insights.scanHome() } },
           stop: { if insights.isMappingHome { insights.cancelDiskScan() } }, read: { since in
            let blueprint = insights.diskMap.blueprint
            let total = blueprint?.topLevelTotal ?? 0
            let measured = blueprint?.measuredCount ?? 0
            // Only a Home map counts: another folder mapped meanwhile belongs to Disk Map, not to this room.
            let report = insights.diskReport.flatMap { insights.isHomeFolder($0.url) ? $0 : nil }
            let fresh = report.map { $0.scannedAt >= since && !$0.cancelled } ?? false
            return Reading(
                running: insights.isScanningDisk && insights.isMappingHome, pending: insights.isChoosingDiskFolder && !insights.isScanningDisk,
                finished: fresh, problem: fresh && report?.isPartial == true ? "Some folders couldn’t be read" : nil,
                fraction: total > 0 ? Double(measured) / Double(total) : nil,
                detail: total > 0 ? "\(measured) of \(total) folders" : "Scanning",
                figure: report.map { RoomFormat.gb($0.allocatedBytes) })
        }, needsAccess: { !insights.hasRememberedHomeAccess })
    }

    private static func developer(_ model: RoomDeveloperModel) -> Source {
        Source(unavailable: {
            model.isScanning || model.canScan ? nil : "Add a folder in Developer"
        }, start: model.scan, stop: model.stop, read: { _ in
            let parts = model.scanTiles
            let done = parts.filter { $0.state == .done }.count
            let figure: String
            if model.worktreeSavings > 0 {
                figure = "Save up to \(RoomFormat.planFree(model.worktreeSavings))"
            } else if model.scanParts.isEmpty {
                figure = model.worktrees?.measuredBytes.map { RoomFormat.gb($0) } ?? "Scanned"
            } else {
                figure = RoomFormat.gb(model.headline.total)
            }
            return Reading(
                running: model.isScanning,
                finished: !parts.isEmpty && done == parts.count,
                problem: model.scanProblem,
                fraction: parts.isEmpty ? nil : Double(done) / Double(parts.count),
                detail: parts.first(where: \.isReading).map { "Scanning \(RoomScanTile.spoken($0.title))" } ?? "Scanning",
                figure: figure)
        }, needsAccess: { model.needsHomeAccess })
    }

    private static func memory(_ insights: RoomInsightsModel) -> Source {
        Source(unavailable: { nil }, start: insights.scanMemory, stop: {}, read: { since in
            let report = insights.memoryReport
            return Reading(
                running: insights.isScanningMemory,
                finished: report.map { $0.scannedAt >= since && $0.totalBytes > 0 } ?? false,
                detail: "Scanning",
                figure: report.map { "\(RoomFormat.memory($0.usedBytes)) in use" })
        })
    }
}
