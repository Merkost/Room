import Foundation
import StoreKit
import SwiftUI

/// When Room asks for an App Store rating: only right after a cleanup moved something to Trash, once per version,
/// never twice within 120 days, and never on the day Room was first opened. macOS also caps the prompt itself
/// (three times a year) and lets people turn it off.
nonisolated struct RoomReviewAsk: Equatable, Codable, Sendable {
    static let quietDays = 120
    static let defaultsKey = "room.reviewAsk"

    var firstOpened: Date?
    var lastAskedVersion: String?
    var lastAskedAt: Date?

    func shouldAsk(afterMovingBytes bytes: Int64, version: String, now: Date, calendar: Calendar) -> Bool {
        guard bytes > 0, lastAskedVersion != version else { return false }
        guard let firstOpened, !calendar.isDate(firstOpened, inSameDayAs: now), firstOpened < now else { return false }
        if let lastAskedAt, let quietUntil = calendar.date(byAdding: .day, value: Self.quietDays, to: lastAskedAt),
           now < quietUntil { return false }
        return true
    }

    mutating func noteOpened(now: Date) { if firstOpened == nil { firstOpened = now } }

    mutating func noteAsked(version: String, now: Date) {
        lastAskedVersion = version
        lastAskedAt = now
    }

    static func load(_ defaults: UserDefaults) -> RoomReviewAsk {
        guard let data = defaults.data(forKey: defaultsKey),
              let value = try? JSONDecoder().decode(RoomReviewAsk.self, from: data) else { return RoomReviewAsk() }
        return value
    }

    func save(_ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}

/// Watches for a finished cleanup and, when `RoomReviewAsk` allows it, asks for a rating a moment later,
/// after the receipt has appeared.
struct RoomReviewAskRoot: ViewModifier {
    let movedReceiptID: UUID?
    let movedBytes: Int64
    var defaults: UserDefaults = .standard
    @Environment(\.requestReview) private var requestReview

    func body(content: Content) -> some View {
        content
            .onAppear {
                var ask = RoomReviewAsk.load(defaults)
                ask.noteOpened(now: Date())
                ask.save(defaults)
            }
            .task(id: movedReceiptID) {
                guard movedReceiptID != nil else { return }
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
                var ask = RoomReviewAsk.load(defaults)
                guard ask.shouldAsk(afterMovingBytes: movedBytes, version: version, now: Date(), calendar: .current) else { return }
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                ask.noteAsked(version: version, now: Date())
                ask.save(defaults)
                requestReview()
            }
    }
}
