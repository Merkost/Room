import CoreGraphics
import Foundation
import QuickLookThumbnailing

actor RoomThumbnailService {
    typealias Generator = @Sendable (URL, Int) async -> CGImage?
    static let shared = RoomThumbnailService()
    nonisolated static let maximumPixelSize = 1024

    nonisolated struct Result: Sendable {
        var image: CGImage? = nil
        var isFolder = false
    }

    private struct CacheKey: Hashable {
        let path: String
        let version: RoomPreviewEligibility.FileVersion
        let pixels: Int
    }

    private let generate: Generator
    private let maxConcurrentRequests: Int
    private let maxCachedImages = 48
    private var cache: [CacheKey: CGImage] = [:]
    private var cacheOrder: [CacheKey] = []
    private var running = 0
    private var waiting: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    init(maxConcurrentRequests: Int = 3, generate: @escaping Generator = RoomSystemThumbnail.generate) {
        self.maxConcurrentRequests = max(1, maxConcurrentRequests)
        self.generate = generate
    }

    func thumbnail(for url: URL, pixelSize: Int, hide: RoomHideState, scope: URL? = nil) async -> Result {
        guard !hide.isOn, await acquireSlot() else { return Result() }
        defer { releaseSlot() }
        guard !Task.isCancelled, let access = RoomPreviewAccess(url: url, scope: scope) else { return Result() }
        defer { withExtendedLifetime(access) {} }

        switch RoomPreviewEligibility.item(at: url) {
        case .unavailable: return Result()
        case .folder: return Result(isFolder: true)
        case .file(let version):
            let pixels = min(max(1, pixelSize), Self.maximumPixelSize)
            let key = CacheKey(path: url.path, version: version, pixels: pixels)
            if let cached = cache[key] { return Result(image: cached) }

            guard !Task.isCancelled, let image = await generate(url, pixels), !Task.isCancelled,
                  case .file(let current) = RoomPreviewEligibility.item(at: url), current == version else { return Result() }
            if cache[key] == nil {
                if cacheOrder.count == maxCachedImages {
                    cache.removeValue(forKey: cacheOrder.removeFirst())
                }
                cacheOrder.append(key)
                cache[key] = image
            }
            return Result(image: image)
        }
    }

    private func acquireSlot() async -> Bool {
        guard !Task.isCancelled else { return false }
        if running < maxConcurrentRequests {
            running += 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    waiting.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(returning: false)
    }

    private func releaseSlot() {
        if waiting.isEmpty {
            running -= 1
        } else {
            waiting.removeFirst().continuation.resume(returning: true)
        }
    }
}

/// Owns the system request and completes it once, even if Quick Look calls back after cancellation.
private actor RoomSystemThumbnail {
    private let request: QLThumbnailGenerator.Request
    private var continuation: CheckedContinuation<CGImage?, Never>?

    init(url: URL, pixels: Int) {
        request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: pixels, height: pixels),
                                               scale: 1, representationTypes: .thumbnail)
    }

    static func generate(_ url: URL, _ pixels: Int) async -> CGImage? {
        await RoomSystemThumbnail(url: url, pixels: pixels).generate()
    }

    private func generate() async -> CGImage? {
        await withTaskCancellationHandler {
            guard !Task.isCancelled else { return nil }
            return await withCheckedContinuation { continuation in
                self.continuation = continuation
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { @Sendable [weak self] representation, _ in
                    let image = representation?.cgImage
                    Task { await self?.finish(image) }
                }
            }
        } onCancel: {
            Task { await self.cancel() }
        }
    }

    private func cancel() {
        guard continuation != nil else { return }
        QLThumbnailGenerator.shared.cancel(request)
        finish(nil)
    }

    private func finish(_ image: CGImage?) {
        continuation?.resume(returning: image)
        continuation = nil
    }
}
