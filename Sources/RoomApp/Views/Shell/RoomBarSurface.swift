import SwiftUI

extension EnvironmentValues {
    /// Draws the floating bars solid, as Reduce Transparency does. The screenshot fixture sets it, because a view's own
    /// bitmap cannot hold Liquid Glass.
    @Entry var roomSolidBars = false
}

/// One floating piece of the window's own controls (the dock's two pieces, the top bar's capsules): Liquid Glass with a
/// hairline edge, or a solid surface when transparency is reduced.
private struct RoomBarSurface<Surface: InsettableShape>: ViewModifier {
    let shape: Surface
    let interactive: Bool
    @Environment(\.roomSolidBars) private var solid
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        Group {
            if solid || reduceTransparency {
                content.background {
                    shape.fill(RoomTokens.Surface.sheetGlass)
                        .shadow(color: RoomTokens.Surface.panelShadow, radius: RoomTokens.Nav.panelShadowRadius,
                                y: RoomTokens.Nav.shadowY)
                }
            } else {
                content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
            }
        }
        .overlay { shape.strokeBorder(RoomTokens.Surface.line, lineWidth: 0.5).allowsHitTesting(false) }
    }
}

extension View {
    func roomBarSurface(_ shape: some InsettableShape, interactive: Bool = false) -> some View {
        modifier(RoomBarSurface(shape: shape, interactive: interactive))
    }
}
