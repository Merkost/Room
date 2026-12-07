import CoreGraphics
import Darwin
import Foundation
import Testing
@testable import RoomApp

struct RoomPreviewTests {
    @Test func focusedRowWinsOverThePointer() {
        let rows = [
            RoomQuickLookRoute("B", pointed: true),
            RoomQuickLookRoute("A", focused: true)
        ]
        #expect(RoomQuickLookRoute.candidates(in: rows, focusIsFree: false) == ["A"])
    }

    @Test func aFocusedControlLeavesTheShortcutAlone() {
        let rows = [RoomQuickLookRoute("B", pointed: true)]
        #expect(RoomQuickLookRoute.candidates(in: rows, focusIsFree: false).isEmpty)
    }

    @Test func hoverUsesTheFrontmostRowOutsideTheCoveredContent() {
        let rows = [
            RoomQuickLookRoute("Covered", focused: true, pointed: true, behindSheet: true),
            RoomQuickLookRoute("Front", pointed: true),
            RoomQuickLookRoute("Back", pointed: true)
        ]
        #expect(RoomQuickLookRoute.candidates(in: rows, focusIsFree: true) == ["Front", "Back"])
        #expect(RoomQuickLookRoute.candidates(in: Array(rows.prefix(1)), focusIsFree: true).isEmpty)
    }

    #if !ROOM_APP_STORE
    @Test @MainActor func theSameRowOpensOnlyWhileItsFileIsLocal() async throws {
        let fixture = try Fixture()
        let url = fixture.directory.appending(path: "arrives-later.txt")
        let target = try #require(RoomPreviewTarget(url: url, hide: .off))
        var shown: [URL] = []
        let action = RoomQuickLookAction(rowID: UUID(), target: target, request: {}) { access, wantsPreview in
            if let access, wantsPreview { shown.append(access.url) }
        }

        #expect(await !action.open())
        try Data("Local".utf8).write(to: url)
        #expect(await action.open())
        try FileManager.default.removeItem(at: url)
        #expect(await !action.open())
        #expect(shown == [url])
    }
    #endif

    @Test func allowsALocalRegularFile() throws {
        let fixture = try Fixture()
        #expect(RoomPreviewEligibility.canRead(fixture.file))
    }

    @Test func refusesMissingItems() throws {
        let fixture = try Fixture()
        #expect(!RoomPreviewEligibility.canRead(fixture.directory.appending(path: "missing")))
    }

    @Test func refusesSymlinksEvenWhenTheirTargetIsLocal() throws {
        let fixture = try Fixture()
        let link = fixture.directory.appending(path: "link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.file)
        #expect(!RoomPreviewEligibility.canRead(link))
    }

    @Test func refusesDatalessFiles() throws {
        let fixture = try Fixture()
        #expect(!RoomPreviewEligibility.canRead(fixture.file, readStat: { _ in
            var info = stat()
            info.st_mode = mode_t(S_IFREG)
            info.st_flags = UInt32(SF_DATALESS)
            return info
        }))
    }

    @Test func lookingNeverMakesMacOSFetchACloudItem() throws {
        let fixture = try Fixture()
        var policy: Int32?
        _ = RoomPreviewEligibility.item(at: fixture.file, readStat: { _ in
            policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
            return nil
        })
        #expect(policy == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    }

    @Test func foldersKeepTheirGlyphWithoutCallingTheGenerator() async throws {
        let fixture = try Fixture()
        let probe = GeneratorProbe()
        let service = RoomThumbnailService(generate: { _, _ in await probe.generate() })
        let result = await service.thumbnail(for: fixture.directory, pixelSize: 32, hide: .off)
        #expect(result.isFolder)
        #expect(result.image == nil)
        #expect(await probe.calls == 0)
    }

    @Test func cacheReusesAnImageUntilTheFileChanges() async throws {
        let fixture = try Fixture()
        let probe = GeneratorProbe()
        let service = RoomThumbnailService(generate: { _, _ in await probe.generate() })

        let first = await service.thumbnail(for: fixture.file, pixelSize: 32, hide: .off)
        let same = await service.thumbnail(for: fixture.file, pixelSize: 32, hide: .off)
        #expect(first.image != nil)
        #expect(same.image != nil)
        #expect(await probe.calls == 1)

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)],
                                              ofItemAtPath: fixture.file.path)
        let changed = await service.thumbnail(for: fixture.file, pixelSize: 32, hide: .off)
        #expect(changed.image != nil)
        #expect(await probe.calls == 2)
    }

    @Test func cacheSeparatesPixelSizes() async throws {
        let fixture = try Fixture()
        let probe = GeneratorProbe()
        let service = RoomThumbnailService(generate: { _, _ in await probe.generate() })
        _ = await service.thumbnail(for: fixture.file, pixelSize: 32, hide: .off)
        _ = await service.thumbnail(for: fixture.file, pixelSize: 64, hide: .off)
        #expect(await probe.calls == 2)
    }

    @Test func hideAndItsTemporaryPeekMakeNoThumbnailRequests() async throws {
        let fixture = try Fixture()
        let probe = GeneratorProbe()
        let service = RoomThumbnailService(generate: { _, _ in await probe.generate() })
        for hide in [RoomHideState(isOn: true), RoomHideState(isOn: true, isPeeking: true)] {
            let result = await service.thumbnail(for: fixture.file, pixelSize: 32, hide: hide)
            #expect(result.image == nil)
        }
        #expect(await probe.calls == 0)
    }

    @Test func generatorConcurrencyStaysWithinTheConfiguredLimit() async throws {
        let fixture = try Fixture()
        let file = fixture.file
        let probe = GeneratorProbe(delay: .milliseconds(35))
        let service = RoomThumbnailService(maxConcurrentRequests: 2, generate: { _, _ in await probe.generate() })
        await withTaskGroup(of: Void.self) { group in
            for pixels in 32..<40 {
                group.addTask { _ = await service.thumbnail(for: file, pixelSize: pixels, hide: .off) }
            }
        }
        #expect(await probe.calls == 8)
        #expect(await probe.peak == 2)
    }

    @Test func cancellationDoesNotCacheAnImageFromAnInFlightRequest() async throws {
        let fixture = try Fixture()
        let file = fixture.file
        let probe = GeneratorProbe(delay: .seconds(2))
        let service = RoomThumbnailService(maxConcurrentRequests: 1, generate: { _, _ in await probe.generate() })
        let request = Task { await service.thumbnail(for: file, pixelSize: 32, hide: .off) }
        await probe.waitForFirstCall()
        request.cancel()
        #expect(await request.value.image == nil)
        #expect(await probe.cancellations == 1)
        await probe.clearDelay()
        #expect(await service.thumbnail(for: fixture.file, pixelSize: 32, hide: .off).image != nil)
        #expect(await probe.calls == 2)
    }

    private final class Fixture {
        let directory: URL
        let file: URL

        init() throws {
            directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            file = directory.appending(path: "local.txt")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("Preview".utf8).write(to: file)
        }

        deinit { try? FileManager.default.removeItem(at: directory) }
    }

    private actor GeneratorProbe {
        private var delay: Duration?
        private var firstCall: CheckedContinuation<Void, Never>?
        private var running = 0
        private(set) var calls = 0
        private(set) var peak = 0
        private(set) var cancellations = 0

        init(delay: Duration? = nil) { self.delay = delay }

        func waitForFirstCall() async {
            guard calls == 0 else { return }
            await withCheckedContinuation { firstCall = $0 }
        }

        func clearDelay() { delay = nil }

        func generate() async -> CGImage? {
            calls += 1
            running += 1
            peak = max(peak, running)
            firstCall?.resume()
            firstCall = nil
            defer { running -= 1 }
            if let delay {
                do { try await Task.sleep(for: delay) } catch { cancellations += 1 }
            }
            return CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                             space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }
}
