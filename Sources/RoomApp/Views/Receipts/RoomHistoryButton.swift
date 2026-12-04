import RoomCore
import SwiftUI

struct RoomHistoryButton: View {
    @Environment(\.roomHide) private var hide
    private var hidden: Bool { hide.masksNow }
    let model: RoomViewModel
    /// What Room moved that is still in Trash.
    let waitingBytes: Int64
    let show: () -> Void

    @Environment(\.roomMotion) private var motion
    @Environment(\.roomAccent) private var accent
    /// The latest receipt that arrived; only a new one pulses the button (clearing the receipt does not).
    @State private var arrivedReceipt: UUID?

    private var waiting: String? {
        guard waitingBytes > 0 else { return nil }
        return hidden ? "Something is still in Trash" : "\(RoomFormat.gb(waitingBytes)) still in Trash"
    }

    private enum Pulse: CaseIterable { case rest, lift, settle }

    var body: some View {
        Button(action: show) {
            Image(systemName: "clock")
                // One pulse when a receipt pill arrives (Reduce Motion: a brief brighten, no scale).
                .phaseAnimator(Pulse.allCases, trigger: arrivedReceipt) { icon, phase in
                    icon.scaleEffect(phase == .lift && motion.isFull ? 1.2 : 1)
                        .opacity(phase == .lift && !motion.isFull ? 0.6 : 1)
                } animation: { phase in
                    switch phase {
                    case .lift: RoomTokens.Motion.quick.delay(RoomReceiptTravel.pulseDelay)
                    case .settle: motion.isFull ? RoomTokens.Motion.success : RoomTokens.Motion.fade
                    case .rest: nil
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if waitingBytes > 0 {
                        Circle().fill(accent.text)
                            .frame(width: RoomTokens.Nav.dot, height: RoomTokens.Nav.dot)
                            .offset(x: RoomTokens.Nav.dot / 2, y: -RoomTokens.Nav.dot / 2)
                    }
                }
                .frame(width: RoomTokens.Dock.barIcon, height: RoomTokens.Dock.barIcon)
                .contentShape(Circle())
        }
        .help(waiting.map { "\($0). History (⌘Y)" } ?? "History (⌘Y)")
        .accessibilityLabel("History")
        .accessibilityValue(waiting ?? "")
        .onChange(of: model.movedReceiptID) { _, new in if let new { arrivedReceipt = new } }
    }
}
