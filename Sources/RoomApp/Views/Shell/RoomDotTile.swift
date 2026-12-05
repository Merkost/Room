import RoomCore
import SwiftUI

/// One amount as a room full of dots. It lights up while it is pointed at or chosen.
struct RoomDotTile: View {
    let name: String
    var masksName = false
    let value: String
    var glyph: RoomGlyph?
    let color: Color
    let size: CGSize
    /// The size after the name, not under it, so more of the room is left to the dots.
    var isInline = false
    /// Nil fills it.
    var dots: Int?
    /// Space that is free is drawn as rings.
    var rings = false
    var lit = false
    var selected = false
    /// The share of it that is ticked, lit instead of all of it.
    var going: Double?
    /// What the pointer is told, when the name alone doesn't say it.
    var hint: String?
    var choose: (() -> Void)?

    @Environment(\.roomHide) private var hide
    @Environment(\.roomMotion) private var motion
    @State private var hovering = false

    /// Enough space for a name, and for dots under it.
    private var isNamed: Bool { size.width >= RoomTokens.DotTile.nameWidth && size.height >= RoomTokens.DotTile.nameHeight }
    private var hasDots: Bool { size.height >= dotsTop + RoomTokens.Screen2.planPitch * 1.3 }
    /// A room too low for two lines and dots keeps the dots and puts its size beside the name.
    private var isOneLine: Bool { isInline || size.height < RoomTokens.Screen2.planDotsTop + RoomTokens.Screen2.planPitch * 2 }
    private var dotsTop: CGFloat { isOneLine ? RoomTokens.DotTile.inlineDotsTop : RoomTokens.Screen2.planDotsTop }

    private var isLit: Bool { lit || selected || hovering && choose != nil }

    var body: some View {
        Group {
            if let choose { Button(action: choose) { room }.buttonStyle(RoomPressStyle()) } else { room }
        }
        .animation(motion.animation(RoomTokens.Motion.quick, fallback: nil), value: isLit)
        .onHover { hovering = $0 }
        .help(masksName && hide.masksNow ? "" : hint ?? name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(masksName && hide.masksNow ? "Folder, name hidden" : name)
        .accessibilityValue(hide.masksNow ? "size hidden" : value)
        .accessibilityAddTraits(choose == nil ? [] : selected ? [.isButton, .isSelected] : .isButton)
    }

    private var room: some View {
        let shape = RoundedRectangle(cornerRadius: RoomTokens.Screen2.mapTileRadius)
        return ZStack(alignment: .topLeading) {
            if rings {
                shape.strokeBorder(RoomTokens.Surface.line2, lineWidth: 1)
            } else {
                shape.fill(color.opacity(isLit && !lit ? RoomTokens.CleanUp.washHover : RoomTokens.CleanUp.wash))
            }
            if hasDots {
                RoomPlanDots(color: color, rings: rings, count: dots, bright: isLit ? .max : 0,
                             brightShare: hide.masksNow ? nil : going, dims: true)
                    .padding(.top, dotsTop)
                    .padding([.horizontal, .bottom], RoomTokens.Space.row + 2)
            }
            if isNamed {
                label
            } else if let glyph {
                RoomGlyphView(glyph: glyph, size: 14, weight: 1.5).foregroundStyle(color).padding(RoomTokens.Space.row + 2)
            }
            if selected { shape.strokeBorder(color, lineWidth: 1.5) }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .contentShape(shape)
    }

    private var nameText: some View {
        Group { if masksName { RoomMaskable(name, kind: .name) } else { Text(name) } }
            .font(RoomTokens.Typography.bodyStrong)
            .foregroundStyle(RoomTokens.Ink.graphite)
            .minimumScaleFactor(0.85)
    }

    /// The size under the name, or after it where the room is low.
    private var label: some View {
        let isLow = size.height < RoomTokens.DotTile.valueHeight || isOneLine && !hasDots
        let layout = isLow || isOneLine ? AnyLayout(HStackLayout(spacing: RoomTokens.Space.row)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
        return layout {
            // Without space for both, the name stays and the symbol goes.
            ViewThatFits(in: .horizontal) {
                if let glyph {
                    HStack(spacing: 6) {
                        RoomGlyphView(glyph: glyph, size: 14, weight: 1.5).foregroundStyle(color)
                        nameText
                    }
                }
                nameText
            }
            if isLow || isOneLine { Spacer(minLength: 0) }
            RoomMaskable(value).font(RoomTokens.Typography.captionNumeric).foregroundStyle(RoomTokens.Ink.secondary).fixedSize()
        }
        .lineLimit(1)
        .padding(.horizontal, RoomTokens.Space.row + 2)
        .padding(.top, isLow ? 0 : RoomTokens.Space.row)
        .frame(maxWidth: .infinity, maxHeight: isLow ? .infinity : nil, alignment: .leading)
    }
}
