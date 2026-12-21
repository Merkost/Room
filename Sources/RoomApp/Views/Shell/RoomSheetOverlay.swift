import SwiftUI

/// A review drawn over a quiet scrim. It keeps its usual top inset whenever there is room for the footer.
/// It materialises from 14 pt higher, 96 % and a 3 pt blur on the 280 ms
/// UI spring with a 160 ms fade; opened from the keyboard it is simply there. The scrim takes every click, so nothing
/// behind it can be used while the review is open; it does not close the review (only Cancel and Escape do).
struct RoomSheetOverlay<Card: View>: ViewModifier {
    let isPresented: Bool
    var animated = true
    @ViewBuilder var card: () -> Card
    @Environment(\.roomMotion) private var motion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content.overlay {
            ZStack(alignment: .top) {
                if isPresented {
                    RoomTokens.Surface.scrim
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {}
                        .transition(.opacity)
                        .accessibilityHidden(true)
                    RoomSheetPlacement {
                        card()
                            .background(reduceTransparency ? RoomTokens.Surface.canvas : RoomTokens.Surface.sheetGlass,
                                        in: RoundedRectangle(cornerRadius: RoomTokens.Screen2.sheetRadius, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: RoomTokens.Screen2.sheetRadius, style: .continuous)
                                .strokeBorder(RoomTokens.Surface.line, lineWidth: 0.5))
                            .shadow(color: RoomTokens.Surface.panelShadow, radius: 30, y: 30)
                    }
                        .transition(motion.isFull ? .modifier(active: RoomSheetMaterialise(shown: false),
                                                              identity: RoomSheetMaterialise(shown: true)) : .opacity)
                        .accessibilityAddTraits(.isModal)
                        .zIndex(1)
                }
            }
            .ignoresSafeArea()
            .animation(animated ? motion.animation(RoomTokens.Motion.glass, fallback: RoomTokens.Motion.fade) : nil,
                       value: isPresented)
        }
    }
}

/// Measure the actual card once per layout, including any new rows after a scan.
nonisolated struct RoomSheetPlacement: Layout {
    private let preferred: CGFloat
    private let margin: CGFloat

    @MainActor init() {
        preferred = RoomTokens.Screen2.sheetTop
        margin = RoomTokens.Space.group
    }

    func top(available: CGFloat, card: CGFloat) -> CGFloat {
        let spare = max(0, available - card)
        return min(preferred, max(spare / 2, spare - margin))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let height = max(0, bounds.height - 2 * margin)
        let space = ProposedViewSize(width: bounds.width, height: height)
        for card in subviews {
            let top = self.top(available: bounds.height, card: card.sizeThatFits(space).height)
            card.place(at: CGPoint(x: bounds.midX, y: bounds.minY + top), anchor: .top, proposal: space)
        }
    }
}

private struct RoomSheetMaterialise: ViewModifier {
    let shown: Bool
    func body(content: Content) -> some View {
        content
            .offset(y: shown ? 0 : -14)
            .scaleEffect(shown ? 1 : 0.96, anchor: .top)
            .blur(radius: shown ? 0 : 3)
            .opacity(shown ? 1 : 0)
    }
}

extension View {
    func roomSheetOverlay<Card: View>(isPresented: Bool, animated: Bool = true,
                                      @ViewBuilder card: @escaping () -> Card) -> some View {
        modifier(RoomSheetOverlay(isPresented: isPresented, animated: animated, card: card))
    }
}
