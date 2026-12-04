import SwiftUI

/// Room's drawn glyphs: 18 x 18 line drawings from the nav-v3 mockup (`room-site/design/nav-v3/index.html`), stroked
/// with round caps. Places, kinds and quiet setting tiles use these; rows that name a real thing use the system icon.
nonisolated enum RoomGlyph: String, CaseIterable, Sendable {
    // Places (sidebar, rail, Go to)
    case overview, diskMap, caches, developer, memory, history, settings
    // Kinds and quiet tiles
    case term, grid, film, doc, box, photo, down, folder, window, target, eye, bar, cal, wave, search, layers, phone, branch, spark
    // Stand-in app glyphs (mockup `GL`) and the sidebar fold
    case hammer, compass, hex, stack, mug, globe, fold

    fileprivate var parts: [RoomGlyphPart] {
        switch self {
        // A house, the folders as blocks, a broom, a terminal and a chip. The first part is the body, filled when open.
        case .overview: [.path("M3 8.1L9 3l6 5.1V13.2q0 1.8-1.8 1.8H4.8Q3 15 3 13.2z"), .path("M7.2 15v-3.1q0-1.4 1.8-1.4t1.8 1.4V15")]
        case .diskMap: [.rect(2.5, 3, 6.9, 12, 2.1), .rect(11.5, 3, 4, 4.6, 1.7), .rect(11.5, 9.8, 4, 5.2, 1.7)]
        case .caches: [.path("M4.8 9.8L3.4 15.4H14.6L13.2 9.8z"), .path("M5.6 7.2H12.4Q13.2 7.2 13.2 8V9.8H4.8V8Q4.8 7.2 5.6 7.2z"),
                       .path("M9 2.5V7.2M7.4 12.8V15.2M10.6 12.8V15.2")]
        case .developer: [.rect(2.5, 3.5, 13, 11, 2.6), .path("M5.6 7l2.2 2-2.2 2M9.8 11.2h2.6")]
        case .memory: [.rect(4.5, 4.5, 9, 9, 2.2), .rect(7.3, 7.3, 3.4, 3.4, 0.9),
                       .path("M7.2 2.4v2.1M10.8 2.4v2.1M7.2 13.5v2.1M10.8 13.5v2.1M2.4 7.2h2.1M2.4 10.8h2.1M13.5 7.2h2.1M13.5 10.8h2.1")]
        case .history: [.path("M4 2.5h10v13l-1.7-1.2-1.6 1.2L9 14.3l-1.7 1.2-1.6-1.2L4 15.5z"),
                        .path("M6.8 6.5h4.4M6.8 9.5h4.4")]
        case .settings: [.path("M2.5 6h3M9.5 6h6M2.5 12h6M12.5 12h3"), .circle(7.5, 6, 2), .circle(10.5, 12, 2)]
        case .term: [.rect(2.5, 4, 13, 10, 2), .path("M5.5 7.5l2 1.5-2 1.5M9.5 10.5h3")]
        case .grid: [.path("M3.5 3.5H8V8H3.5zM10 3.5h4.5V8H10zM3.5 10H8v4.5H3.5zM10 10h4.5v4.5H10z")]
        case .film: [.rect(3, 4, 12, 10, 1.5), .path("M6 4v10M12 4v10")]
        case .doc: [.path("M5 2.5h5.5l3 3v10H5z"), .path("M10.5 2.5v3h3")]
        case .box: [.path("M3.5 6.5L9 3.5l5.5 3v5.5L9 15l-5.5-3z"), .path("M3.5 6.5L9 9.5l5.5-3M9 9.5V15")]
        case .photo: [.rect(2.5, 4, 13, 10, 2), .circle(6.5, 7.8, 1.2), .path("M3 13l3.5-3 3 2.5 2.5-2 3 2.5")]
        case .down: [.path("M9 3.5v8M5.5 8.5L9 12l3.5-3.5M4 14.5h10")]
        case .folder: [.path("M2.5 5.5q0-1 1-1h3L8 6h6.5q1 0 1 1v6q0 1-1 1h-11q-1 0-1-1z")]
        case .window: [.rect(2.5, 3.5, 13, 11, 2), .path("M2.5 7h13")]
        case .target: [.circle(9, 9, 5.5), .circle(9, 9, 2)]
        case .eye: [.path("M2.5 9q2.5-4.5 6.5-4.5T15.5 9q-2.5 4.5-6.5 4.5T2.5 9z"), .circle(9, 9, 1.8)]
        case .bar: [.rect(2.5, 5, 13, 8, 2), .path("M11 9h2")]
        case .cal: [.rect(3, 4, 12, 11, 2), .path("M3 7.5h12M6.5 2.5v3M11.5 2.5v3")]
        case .wave: [.path("M2.5 9q2-4 3.5-2t1.5 2q1.5 4 3 2t2-2q1-1.5 3-1")]
        case .search: [.circle(7.5, 7.5, 4.5), .path("M11 11l4 4")]
        case .layers: [.path("M9 3.5l6 3-6 3-6-3z"), .path("M3 9.5l6 3 6-3M3 12.5l6 3 6-3")]
        case .phone: [.rect(5.5, 2.5, 7, 13, 1.8), .path("M8 13h2")]
        case .branch: [.circle(5.5, 4.5, 1.5), .circle(5.5, 13.5, 1.5), .circle(12.5, 6.5, 1.5),
                       .path("M5.5 6v6M12.5 8q0 3-7 4")]
        case .spark: [.path("M9 3v3M9 12v3M3 9h3M12 9h3M5 5l2 2M11 11l2 2M13 5l-2 2M7 11l-2 2")]
        case .hammer: [.path("M10.5 3.5l4 4-2 2-4-4z"), .path("M9.5 8.5L4 14")]
        case .compass: [.circle(9, 9, 5.5), .path("M11.5 6.5l-1.5 3.5-3.5 1.5L8 8z")]
        case .hex: [.path("M9 2.8l5.4 3.1v6.2L9 15.2l-5.4-3.1V5.9z")]
        case .stack: [.path("M3.5 10h3v3h-3zM7.5 10h3v3h-3zM11.5 10h3v3h-3zM7.5 6h3v3h-3z")]
        case .mug: [.path("M4.5 6h8v5q0 3-3 3h-2q-3 0-3-3z"), .path("M12.5 7.5h1q1.5 0 1.5 1.5t-1.5 1.5h-1")]
        case .globe: [.circle(9, 9, 5.5), .path("M3.5 9h11M9 3.5q2.8 5.5 0 11M9 3.5q-2.8 5.5 0 11")]
        case .fold: [.rect(2.5, 3.5, 13, 11, 3), .path("M7 3.5v11")]
        }
    }

    /// The path in the glyph's own 18 x 18 box.
    var path: Path {
        var path = Path()
        for part in parts { part.add(to: &path) }
        return path
    }

    /// The part that is softly filled when the glyph stands for the open place.
    var body: Path {
        var path = Path()
        parts.first?.add(to: &path)
        return path
    }

    static let viewBox: CGFloat = 18
}

private nonisolated enum RoomGlyphPart: Sendable {
    case path(String)
    case rect(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)
    case circle(CGFloat, CGFloat, CGFloat)

    func add(to path: inout Path) {
        switch self {
        case .path(let d): RoomGlyphPathParser.add(d, to: &path)
        case .rect(let x, let y, let w, let h, let r):
            path.addRoundedRect(in: CGRect(x: x, y: y, width: w, height: h), cornerSize: CGSize(width: r, height: r))
        case .circle(let x, let y, let r):
            path.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        }
    }
}

/// The small subset of SVG path data the glyphs use: M L H V Q T Z, absolute and relative, with implicit repeats.
nonisolated enum RoomGlyphPathParser {
    static func add(_ data: String, to path: inout Path) {
        var scanner = Tokens(data)
        var current = CGPoint.zero, start = CGPoint.zero, lastControl: CGPoint?
        var command: Character = "M"
        while let next = scanner.next() {
            if case .command(let c) = next { command = c } else { scanner.pushBack(next) }
            let relative = command.isLowercase
            let base = relative ? current : .zero
            switch command.uppercased().first! {
            case "M":
                guard let x = scanner.number(), let y = scanner.number() else { return }
                current = CGPoint(x: base.x + x, y: base.y + y); start = current
                path.move(to: current)
                command = relative ? "l" : "L"   // implicit lineto after a moveto pair
                lastControl = nil
            case "L":
                guard let x = scanner.number(), let y = scanner.number() else { return }
                current = CGPoint(x: base.x + x, y: base.y + y); path.addLine(to: current); lastControl = nil
            case "H":
                guard let x = scanner.number() else { return }
                current.x = (relative ? current.x : 0) + x; path.addLine(to: current); lastControl = nil
            case "V":
                guard let y = scanner.number() else { return }
                current.y = (relative ? current.y : 0) + y; path.addLine(to: current); lastControl = nil
            case "Q":
                guard let cx = scanner.number(), let cy = scanner.number(),
                      let x = scanner.number(), let y = scanner.number() else { return }
                let control = CGPoint(x: base.x + cx, y: base.y + cy)
                current = CGPoint(x: base.x + x, y: base.y + y)
                path.addQuadCurve(to: current, control: control); lastControl = control
            case "T":
                guard let x = scanner.number(), let y = scanner.number() else { return }
                let control = lastControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                current = CGPoint(x: base.x + x, y: base.y + y)
                path.addQuadCurve(to: current, control: control); lastControl = control
            case "Z":
                path.closeSubpath(); current = start; lastControl = nil
            default:
                return
            }
        }
    }

    enum Token: Equatable { case command(Character), number(CGFloat) }

    struct Tokens {
        private let chars: [Character]
        private var index = 0
        private var pushed: Token?

        init(_ text: String) { chars = Array(text) }

        mutating func pushBack(_ token: Token) { pushed = token }

        mutating func number() -> CGFloat? {
            guard let token = next() else { return nil }
            if case .number(let value) = token { return value }
            pushBack(token)
            return nil
        }

        mutating func next() -> Token? {
            if let pushed { self.pushed = nil; return pushed }
            while index < chars.count, chars[index] == " " || chars[index] == "," { index += 1 }
            guard index < chars.count else { return nil }
            let c = chars[index]
            if c.isLetter { index += 1; return .command(c) }
            var text = String(c); index += 1
            var seenDot = c == "."
            while index < chars.count {
                let d = chars[index]
                if d.isNumber { text.append(d) }
                else if d == "." && !seenDot { seenDot = true; text.append(d) }
                else { break }
                index += 1
            }
            return Double(text).map { .number(CGFloat($0)) }
        }
    }
}

/// A glyph scaled into its frame. The stroke stays the mockup's weight at 18 pt and scales with the frame.
nonisolated struct RoomGlyphShape: Shape {
    let glyph: RoomGlyph
    var bodyOnly = false
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / RoomGlyph.viewBox
        return (bodyOnly ? glyph.body : glyph.path).applying(CGAffineTransform(scaleX: scale, y: scale)
            .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)))
    }
}

struct RoomGlyphView: View {
    let glyph: RoomGlyph
    var size: CGFloat = RoomTokens.Nav.glyph
    var weight: CGFloat = RoomTokens.Nav.glyphStroke
    var filled = false

    var body: some View {
        RoomGlyphShape(glyph: glyph)
            .stroke(style: StrokeStyle(lineWidth: weight * size / RoomGlyph.viewBox, lineCap: .round, lineJoin: .round))
            .background { if filled { RoomGlyphShape(glyph: glyph, bodyOnly: true).opacity(RoomTokens.Nav.glyphFill) } }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
