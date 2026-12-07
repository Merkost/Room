// The mark as a template NSImage whose room fills with pressure (hollow 0, half 0.5, full 1).
// Spec: 02 §11, 10-MENU-BAR-AND-POPOVER.md §3. Geometry is RoomMark.svg; nothing rotates.
import AppKit

nonisolated enum RoomPocketMark {
    /// Maps a point in the SVG's 64-unit space (y down) to where it is drawn.
    typealias Point = (CGFloat, CGFloat) -> CGPoint

    /// The room, with its bottom-right corner taken out.
    static func roomPath(_ f: Point) -> CGPath {
        let p = CGMutablePath()
        p.move(to: f(22, 12)); p.addLine(to: f(42, 12))
        p.addCurve(to: f(52, 22), control1: f(47.5, 12), control2: f(52, 16.5))
        p.addLine(to: f(52, 28.5))
        p.addCurve(to: f(47.5, 33), control1: f(52, 30.975), control2: f(49.975, 33))
        p.addLine(to: f(39, 33))
        p.addCurve(to: f(33, 39), control1: f(35.7, 33), control2: f(33, 35.7))
        p.addLine(to: f(33, 47.5))
        p.addCurve(to: f(28.5, 52), control1: f(33, 49.975), control2: f(30.975, 52))
        p.addLine(to: f(22, 52))
        p.addCurve(to: f(12, 42), control1: f(16.5, 52), control2: f(12, 47.5))
        p.addLine(to: f(12, 22))
        p.addCurve(to: f(22, 12), control1: f(12, 16.5), control2: f(16.5, 12))
        p.closeSubpath(); return p
    }

    /// The piece lifted out of that corner.
    static func tilePath(_ f: Point) -> CGPath {
        let p = CGMutablePath()
        p.move(to: f(42, 37)); p.addLine(to: f(47, 37))
        p.addCurve(to: f(52, 42), control1: f(49.75, 37), control2: f(52, 39.25))
        p.addLine(to: f(52, 47))
        p.addCurve(to: f(47, 52), control1: f(52, 49.75), control2: f(49.75, 52))
        p.addLine(to: f(42, 52))
        p.addCurve(to: f(37, 47), control1: f(39.25, 52), control2: f(37, 49.75))
        p.addLine(to: f(37, 42))
        p.addCurve(to: f(42, 37), control1: f(37, 39.25), control2: f(39.25, 37))
        p.closeSubpath(); return p
    }

    /// What empties when the room is not full: the room, drawn in by its wall.
    static func pocketPath(_ f: Point) -> CGPath {
        let p = CGMutablePath()
        p.move(to: f(23, 18)); p.addLine(to: f(41, 18))
        p.addCurve(to: f(46, 23), control1: f(43.75, 18), control2: f(46, 20.25))
        p.addLine(to: f(46, 24.5))
        p.addCurve(to: f(43.5, 27), control1: f(46, 25.875), control2: f(44.875, 27))
        p.addLine(to: f(39, 27))
        p.addCurve(to: f(27, 39), control1: f(32.4, 27), control2: f(27, 32.4))
        p.addLine(to: f(27, 43.5))
        p.addCurve(to: f(24.5, 46), control1: f(27, 44.875), control2: f(25.875, 46))
        p.addLine(to: f(23, 46))
        p.addCurve(to: f(18, 41), control1: f(20.25, 46), control2: f(18, 43.75))
        p.addLine(to: f(18, 23))
        p.addCurve(to: f(23, 18), control1: f(18, 20.25), control2: f(20.25, 18))
        p.closeSubpath(); return p
    }

    /// Board viewBox is "8 8 48 48": the 64-unit mark is cropped to its 48-unit body so 16 pt = 48 units.
    private static func transform(_ r: CGRect) -> Point {
        let s = min(r.width, r.height) / 48
        // AppKit's y axis points up: flip so the SVG's y=12 is the top edge.
        return { x, y in CGPoint(x: r.minX + (x - 8) * s, y: r.maxY - (y - 8) * s) }
    }

    /// fill: 0 hollow, 0.5 half (elevated or below goal), 1 full (critical).
    /// Without a tint the image is a template and the menu bar draws it in its own label colour.
    /// With a tint it is a coloured, non-template image: macOS ignores `NSStatusBarButton.contentTintColor`
    /// on template images (measured on macOS 26+: a template tinted `.systemOrange` still draws black),
    /// so the colour has to be in the image. The drawing handler runs again for each appearance and resolves
    /// the dynamic colour for it, so a light and a dark menu bar each get their own step.
    static func image(fill: Double, pointSize: CGFloat = 16, tint: NSColor? = nil) -> NSImage {
        let size = NSSize(width: pointSize, height: pointSize)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            var color = NSColor.black.cgColor
            NSAppearance.currentDrawing().performAsCurrentDrawingAppearance {
                color = (tint ?? NSColor.black).cgColor
            }
            let point = transform(rect)
            ctx.setFillColor(color)
            ctx.addPath(roomPath(point)); ctx.fillPath()      // the solid room
            // Erase the part of the pocket that is not filled yet, from the top down to the fill line. Erasing leaves every
            // edge anti-aliased once; filling a clipped rectangle over a hollow mark would count the pocket's edge pixels
            // twice and leave a faint seam in a full pocket.
            let f = min(1, max(0, fill))
            if f < 1 {
                ctx.saveGState()
                let pocketTop = point(0, 18).y, pocketBottom = point(0, 46).y
                let line = pocketBottom + (pocketTop - pocketBottom) * CGFloat(f)     // top of the filled part; fills from the bottom
                ctx.clip(to: CGRect(x: rect.minX, y: line, width: rect.width, height: rect.maxY - line))
                ctx.setBlendMode(.clear)
                ctx.addPath(pocketPath(point)); ctx.fillPath()
                ctx.restoreGState()
            }
            ctx.addPath(tilePath(point)); ctx.fillPath()
            return true
        }
        image.isTemplate = tint == nil
        image.accessibilityDescription = "Room"
        return image
    }
}
