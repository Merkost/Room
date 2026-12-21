import SwiftUI

/// The headline that answers a screen's question, number first: "64 GB" in ink, " free" in the quiet ink.
nonisolated struct RoomHeadline: Equatable, Sendable {
    /// The figure (a size goes through `RoomFormat.gb`); nil for a words-only headline such as "All clear".
    var figure: String?
    var words: String
    /// Whether Hide masks the figure (sizes yes; "9 of 16 GB" memory figures too).
    var masksFigure = true
    /// Whether Hide masks the words (a folder name in "in Developer").
    var masksWords = false

    static func words(_ text: String) -> RoomHeadline { RoomHeadline(figure: nil, words: text, masksFigure: false) }

    func spoken(hidden: Bool) -> String {
        let f = figure.map { masksFigure && hidden ? "Size hidden" : $0 }
        let w = masksWords && hidden ? "name hidden" : words
        return [f, w].compactMap { $0 }.joined(separator: " ")
    }
}

/// nav-v3 screen hierarchy (FEATURES rules 1 to 4): one serif headline, one supporting line, the evidence, one quiet
/// note at the bottom left and at most one filled button at the bottom right. The filled button is the caller's, so
/// the one-filled lint still sees it in the screen's own file.
struct RoomScreenFrame<Evidence: View, Action: View>: View {
    let headline: RoomHeadline
    var supporting: String?
    var supportingMasked = false
    var note: String?
    /// Whether the note holds a size that Hide masks.
    var noteMasked = false
    /// A quiet line with a control, after the note (Developer's "Folders…").
    var noteAccessory: AnyView? = nil
    var separatesNoteAccessory = false
    /// What sits across from the headline: a view switch, or a second figure.
    var headlineAccessory: AnyView? = nil
    var headlineLineLimit = 2
    /// A shorter header leaves the working area to the map, inventory or live chart.
    var compactHeader = false
    var scrollsEvidence = false
    /// False when the evidence staggers its own rows in (`roomEnter(2 + index)`).
    var entersEvidence = true
    @ViewBuilder var evidence: () -> Evidence
    @ViewBuilder var action: () -> Action

    @Environment(\.roomScreenInsets) private var insets
    @Environment(\.roomScreenSize) private var screenSize
    @Environment(\.roomHide) private var hide
    @Environment(\.roomMotion) private var motion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .lastTextBaseline, spacing: RoomTokens.Space.group) {
                RoomHeadlineView(headline: headline, compact: compactHeader || screenSize.width < RoomTokens.Screen.compactBreakpoint,
                                 lineLimit: headlineLineLimit)
                    .animation(motion.animation(RoomTokens.Motion.ui, fallback: nil), value: headline)
                if let headlineAccessory {
                    Spacer(minLength: 0)
                    headlineAccessory.fixedSize()
                }
            }
            .roomEnter(0)
            .padding(.top, compactHeader ? RoomTokens.Space.inner : RoomTokens.Screen2.headlineTop)
            if let supporting {
                Group {
                    if supportingMasked { RoomMaskable(supporting) } else { Text(supporting) }
                }
                .font(RoomTokens.Screen2.supporting)
                .foregroundStyle(RoomTokens.Ink.secondary)
                .padding(.top, RoomTokens.Screen2.supportingGap)
                .fixedSize(horizontal: false, vertical: true)
                .roomEnter(1)
            }
            Group {
                if scrollsEvidence {
                    ScrollView { evidence().frame(maxWidth: .infinity, alignment: .topLeading) }
                        .scrollIndicators(.automatic)
                        .roomScrollFade()
                } else {
                    // The evidence takes all the height left, so one that can grow (the floor plan) fills the screen.
                    evidence().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .modifier(RoomEnterIf(enabled: entersEvidence, index: 2))
            .padding(.top, compactHeader ? RoomTokens.Space.group : RoomTokens.Screen2.evidenceGap)
            HStack(alignment: .center, spacing: RoomTokens.Space.group) {
                if let note {
                    Group {
                        if noteMasked { RoomMaskable(note) } else { Text(note) }
                    }
                        .font(RoomTokens.Typography.body)
                        .foregroundStyle(RoomTokens.Ink.secondary)
                        .lineLimit(separatesNoteAccessory ? 1 : 2)
                        .contentTransition(.opacity)
                        .animation(motion.animation(RoomTokens.Motion.quick, fallback: RoomTokens.Motion.fade), value: note)
                }
                if separatesNoteAccessory { Spacer(minLength: 0) }
                noteAccessory
                if !separatesNoteAccessory { Spacer(minLength: 0) }
                action()
            }
            .frame(minHeight: RoomTokens.Overview.actionHeight)
            .padding(.top, RoomTokens.Screen2.footerGap)
        }
        .padding(EdgeInsets(top: insets.top, leading: insets.leading, bottom: insets.bottom, trailing: insets.trailing))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct RoomHeadlineView: View {
    let headline: RoomHeadline
    var compact = false
    var lineLimit = 2
    @Environment(\.roomHide) private var hide

    var body: some View {
        let figure = headline.figure.map { headline.masksFigure ? RoomHideMask.display($0, kind: .figure, hide: hide) : $0 }
        let words = headline.masksWords ? RoomHideMask.display(headline.words, kind: .name, hide: hide) : headline.words
        let text: Text = if let figure {
            Text("\(Text(verbatim: figure).foregroundStyle(RoomTokens.Ink.graphite))\(Text(verbatim: words.isEmpty ? "" : " " + words).foregroundStyle(RoomTokens.Ink.tertiary))")
        } else {
            Text(verbatim: words).foregroundStyle(RoomTokens.Ink.graphite)
        }
        text
            .font(compact ? RoomTokens.Screen2.headlineCompact : RoomTokens.Screen2.headline)
            .tracking(RoomTokens.Screen2.headlineTracking)
            .monospacedDigit()
            .lineLimit(lineLimit)
            .minimumScaleFactor(0.6)
            .contentTransition(.numericText())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(headline.spoken(hidden: hide.masksNow))
            .accessibilityAddTraits(.isHeader)
    }
}

private struct RoomEnterIf: ViewModifier {
    let enabled: Bool
    let index: Int
    func body(content: Content) -> some View {
        if enabled { content.roomEnter(index) } else { content }
    }
}

extension View {
    /// A row cut by the bottom edge fades out, so it reads as "scroll for more", not as broken.
    func roomScrollFade() -> some View {
        mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: RoomTokens.Space.group)
            }
        }
    }
}
