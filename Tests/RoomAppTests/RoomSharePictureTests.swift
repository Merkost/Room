import Foundation
import ImageIO
import SwiftUI
import Testing
@testable import RoomApp

struct RoomSharePictureTests {
    @Test func pictureNeedsMeasuredCapacity() {
        #expect(RoomSharePicture.overview(capacity: nil, homeKinds: nil) == nil)
        let full = RoomVolumeCapacity(capacityBytes: 500_000_000_000, freeBytes: 0)
        let picture = RoomSharePicture.overview(capacity: full, homeKinds: nil)
        #expect(picture?.freeBytes == 0)
        #expect(picture?.usedBytes == 500_000_000_000)
    }

    @Test func pictureKeepsOnlyKnownKindsAndSizes() throws {
        let free: Int64 = 128_000_000_000
        let capacity: Int64 = 500_000_000_000
        let named = RoomVolumeCapacity(capacityBytes: capacity, freeBytes: free,
                                       volumeID: "private-computer-id", volumeName: "Personal disk")
        let anonymous = RoomVolumeCapacity(capacityBytes: capacity, freeBytes: free)
        let names = ["/Users/Sample/Private folder", "Confidential.pdf", "Private app.app"]
        let measured = RoomHomeKinds(kinds: [("media", 34), ("documents", 41)], mappedBytes: 75_000_000_000,
                                    notMappedBytes: 297_000_000_000, mappedAt: .distantPast)
        var withUnexpectedKeys = measured
        withUnexpectedKeys.kinds += names.map { ($0, 10) }

        let picture = try #require(RoomSharePicture.overview(capacity: named, homeKinds: withUnexpectedKeys))
        #expect(picture == RoomSharePicture.overview(capacity: anonymous, homeKinds: measured))
        #expect(picture.kindBytes == [.media: 34_000_000_000, .documents: 41_000_000_000])
        #expect(picture.unmappedBytes == 297_000_000_000)
        #expect(Set(Mirror(reflecting: picture).children.compactMap(\.label)) == ["capacityBytes", "freeBytes", "kindBytes"])
    }

    @Test @MainActor func pngEncodesBothAppearances() async throws {
        let capacity = RoomVolumeCapacity(capacityBytes: 500_000_000_000, freeBytes: 128_000_000_000)
        let picture = try #require(RoomSharePicture.overview(capacity: capacity, homeKinds: nil))
        let date = Date(timeIntervalSince1970: 1_797_249_600)
        let light = try #require(RoomSharePictureArtwork(picture: picture, date: date, scheme: .light).rasterize())
        let dark = try #require(RoomSharePictureArtwork(picture: picture, date: date, scheme: .dark).rasterize())
        let lightPNG = try #require(await RoomSharePicturePNG.encode(light))
        let darkPNG = try #require(await RoomSharePicturePNG.encode(dark))
        #expect(lightPNG.data != darkPNG.data)
        let source = try #require(CGImageSourceCreateWithData(lightPNG.data as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
        #expect(properties[kCGImagePropertyPixelWidth as String] as? Int == 1_520)
        #expect(properties[kCGImagePropertyPixelHeight as String] as? Int == 1_200)
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        #expect(Set(exif.keys).isSubset(of: [kCGImagePropertyExifColorSpace as String,
            kCGImagePropertyExifPixelXDimension as String, kCGImagePropertyExifPixelYDimension as String]))
        #expect(properties[kCGImagePropertyIPTCDictionary as String] == nil)
    }

    @Test @MainActor func pictureUsesTheScaleOfItsDotPlan() {
        for (capacity, expected) in [(494_000_000_000 as Int64, "2 GB"), (994_000_000_000, "4 GB")] {
            let picture = RoomSharePicture(capacityBytes: capacity, freeBytes: 128_000_000_000, kindBytes: [:])
            let artwork = RoomSharePictureArtwork(picture: picture, date: .distantPast,
                scheme: .light, locale: Locale(identifier: "en_US"))
            #expect(artwork.dotScaleCaption == "Each dot is about \(expected)")
        }
    }

    @Test func savingPictureDoesNotReplaceAnExistingFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("Room.png")
        let first = RoomSharePicturePNG(data: Data([1]))
        let second = RoomSharePicturePNG(data: Data([2]))
        try await first.saveNewFile(to: path)
        do {
            try await second.saveNewFile(to: path)
            Issue.record("Saving over an existing file should fail.")
        } catch let error as CocoaError {
            #expect(error.code == .fileWriteFileExists)
        }
        #expect(try Data(contentsOf: path) == first.data)
    }
}
