import AppKit

/// The disk's status item glyph: a ring that fills clockwise with how full the disk is, over a faint track, with a dot
/// in the middle while free space is under the goal.
/// `nonisolated` for the same reason as the stacked item: AppKit may draw it on any thread.
nonisolated enum RoomDiskGauge {
    /// The ring's middle line, as a share of half the image; its width and the dot, as shares of the whole.
    static let radiusShare = 0.74
    static let widthShare = 0.17
    private static let dotShare = 0.28
    private static let trackAlpha = 0.28

    /// Always the menu bar's own ink: a template, unless the caller is drawing into a picture of its own. A warning
    /// colour can vanish into a wallpaper, so the warning is a shape.
    static func image(used: Double, pointSize: CGFloat = 16, belowGoal: Bool = false, ink: NSColor? = nil) -> NSImage {
        let share = min(1, max(0, used))
        let image = NSImage(size: NSSize(width: pointSize, height: pointSize), flipped: false) { rect in
            var colour = NSColor.black
            NSAppearance.currentDrawing().performAsCurrentDrawingAppearance {
                colour = (ink ?? .black).usingColorSpace(.sRGB) ?? .black
            }
            let side = min(rect.width, rect.height)
            let centre = NSPoint(x: rect.midX, y: rect.midY)
            func circle(_ radius: CGFloat) -> NSBezierPath {
                NSBezierPath(ovalIn: NSRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
            }
            let radius = side / 2 * radiusShare
            func stroke(_ path: NSBezierPath, _ colour: NSColor) {
                path.lineWidth = side * widthShare
                path.lineCapStyle = .round
                colour.setStroke()
                path.stroke()
            }
            stroke(circle(radius), colour.withAlphaComponent(colour.alphaComponent * trackAlpha))
            if share >= 1 {
                stroke(circle(radius), colour)
            } else if share > 0 {
                let arc = NSBezierPath()
                arc.appendArc(withCenter: centre, radius: radius, startAngle: 90, endAngle: 90 - 360 * share, clockwise: true)
                stroke(arc, colour)
            }
            if belowGoal {
                colour.setFill()
                circle(side * dotShare / 2).fill()
            }
            return true
        }
        image.isTemplate = ink == nil
        image.cacheMode = .never
        return image
    }

    /// How full the disk is, in twenty-fourths: finer steps would not show at menu bar size. Nil without a reading.
    static func used(free: Int64?, capacity: Int64?) -> Double? {
        guard let free, let capacity, capacity > 0 else { return nil }
        let share = Double(capacity - min(capacity, max(0, free))) / Double(capacity)
        return (share * 24).rounded() / 24
    }
}
