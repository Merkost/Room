import SwiftUI

// Room 1.2 navigation and screen hierarchy (nav-v3 mockup). Every literal the redesign needs lives here.
extension RoomTokens {
    enum Nav {
        // Column: a floating glass panel inset from the window edge (mockup `.side`)
        static let labelledWidth: CGFloat = 256
        static let railWidth: CGFloat = 62
        static let columnPadding: CGFloat = 8
        static let panelMargin: CGFloat = 8
        static let panelRadius: CGFloat = 16
        static let panelTop: CGFloat = 12
        static let panelBottom: CGFloat = 10
        static let panelShadowRadius: CGFloat = 12
        static let panelShadowY: CGFloat = 8
        /// The traffic-light row at the top of the panel (lights drawn by the system, the fold button on the right).
        static let lightsRow: CGFloat = 30
        static let lightsBottom: CGFloat = 14
        static let foldSize: CGFloat = 26
        static let foldRadius: CGFloat = 8
        /// Lines the fold button up with the system traffic lights' centre.
        static let foldLift: CGFloat = -5
        // Rows
        static let rowHeight: CGFloat = 38
        static let rowGap: CGFloat = 2
        static let rowInsetLeading: CGFloat = 5
        static let rowInsetTrailing: CGFloat = 8
        static let rowColumnGap: CGFloat = 10
        static let tile: CGFloat = 28
        static let tileRadius: CGFloat = 9
        static let glyph: CGFloat = 18
        static let glyphStroke: CGFloat = 1.4
        static let glyphFill: Double = 0.28
        static let ringInset: CGFloat = 1
        static let ringRadius: CGFloat = 8.5
        static let ringStroke: CGFloat = 2
        static let checkStroke: CGFloat = 1.8
        static let pillRadius: CGFloat = 11
        static let unseenDot: CGFloat = 8
        static let label = Font.system(size: 13.5, weight: .medium)
        static let labelSelected = Font.system(size: 13.5, weight: .semibold)
        static let labelQuiet = Font.system(size: 13.5, weight: .regular)
        static let value = Font.system(size: 12, weight: .regular).monospacedDigit()
        static let valueUnseen = Font.system(size: 12, weight: .semibold).monospacedDigit()
        static let sentence = Font.system(size: 11.5, weight: .regular).monospacedDigit()
        static let group = Font.system(size: 11.5, weight: .regular)
        static let groupTop: CGFloat = 10
        static let groupBottom: CGFloat = 5
        // Counted dots
        static let dot: CGFloat = 5
        static let dotGap: CGFloat = 3
        nonisolated static let dotMax = 12
        static let dotNowScale: CGFloat = 1.35
        // Memory sparkline
        static let sparkSize = CGSize(width: 46, height: 16)
        nonisolated static let sparkSamples = 14
        static let sparkStroke: CGFloat = 1.3
        static let sparkDot: CGFloat = 4
        // Footer nameplate
        // Go to field
        static let goHeight: CGFloat = 30
        static let goRadius: CGFloat = 9
        static let goFont = Font.system(size: 12.5, weight: .regular)
        static let goBottom: CGFloat = 12
        static let railGroupGap: CGFloat = 10
        // Rail peek
        static let peekDelay: Duration = .milliseconds(350)
        static let peekWarm: TimeInterval = 0.6
        static let peekRadius: CGFloat = 12
        static let peekGap: CGFloat = 4
        // Row timing (dwell times, not motion)
        static let settle: Duration = .seconds(4)
        static let shadowRadius: CGFloat = 4
        static let shadowY: CGFloat = 2
    }

    /// The floating dock (the places, then the screen's next step as its own glass piece) and the top bar's controls.
    enum Dock {
        static let margin: CGFloat = 12
        static let padding: CGFloat = 5
        static let itemWidth: CGFloat = 50
        static let glyph: CGFloat = 22
        /// The open place also says its name. One width for every name, so the dock itself never changes size.
        static let openWidth: CGFloat = 126
        static let itemHeight: CGFloat = 46
        static let itemRadius: CGFloat = itemHeight / 2
        static let itemGap: CGFloat = 2
        /// Between the places and the screen's next step.
        static let pieceGap: CGFloat = 10
        static let hoverLift: CGFloat = 2
        /// How long the pointer rests on a place before its summary shows.
        static let peekDelay: Duration = .milliseconds(200)
        /// Both pieces share one height: the places, the next step's button and the round second action.
        static let actionHeight: CGFloat = itemHeight + padding * 2
        static let sideSize: CGFloat = actionHeight
        static let sideGap: CGFloat = 8
        /// The action slot's fixed width, so the places never move. The button fills it, less the second action.
        static let slotWidth: CGFloat = 272
        static let mainFont = Font.system(size: 14, weight: .semibold)
        /// The amount beside the button's verb, in the headline's type.
        static let mainFigure = Font.custom(RoomDS.displayFamilyName, fixedSize: 20).weight(.medium)
        static let mainInset: CGFloat = 16
        /// The round end of the main button: what pressing it does, as a symbol.
        static let well: CGFloat = 40
        static let wellInset: CGFloat = (actionHeight - well) / 2
        static let wellFill: Double = 0.16
        static let wellSymbol = Font.system(size: 14, weight: .bold)
        static let wellStroke: CGFloat = 3
        static let wellStop: CGFloat = 11
        static let wellStopRadius: CGFloat = 3
        /// How far a forward arrow leans towards where it leads when pointed at.
        static let wellLean: CGFloat = 2
        static let waitingDash: [CGFloat] = [4, 4]
        static let barIcon: CGFloat = 28
        static let barPadding: CGFloat = 3
        static let barText = Font.system(size: 12.5, weight: .medium)
        static let barShortcut = Font.system(size: 11, weight: .medium)
        static let title = Font.system(size: 13, weight: .semibold)
        static let mark: CGFloat = 8
        /// What screens leave free at the bottom so nothing hides behind the dock.
        static let reserve: CGFloat = margin + actionHeight + 8
        /// Clears the window's close, minimise and zoom buttons in the top bar.
        static let trafficLights: CGFloat = 78
    }

    /// The screen hierarchy: one serif headline (number first), one supporting line, the evidence, a quiet note and
    /// at most one filled button.
    enum Screen2 {
        static let headline = Font.custom(RoomDS.displayFamilyName, fixedSize: 62).weight(.medium)
        static let headlineCompact = Font.custom(RoomDS.displayFamilyName, fixedSize: 42).weight(.medium)
        static let headlineTracking: CGFloat = -1.55
        static let supporting = Font.system(size: 15, weight: .regular)
        static let headlineTop: CGFloat = 26
        static let supportingGap: CGFloat = 3
        static let supportingLine: CGFloat = 19
        static let evidenceGap: CGFloat = 32
        static let footerGap: CGFloat = 18
        static let listRow: CGFloat = 40
        static let listName = Font.system(size: 13.5, weight: .medium)
        static let listMeta = Font.system(size: 12, weight: .regular)
        static let listValue = Font.system(size: 13, weight: .semibold).monospacedDigit()
        static let listNameColumn: CGFloat = 250
        static let listNameColumnWide: CGFloat = 330
        /// Clean Up says what is lost before what a place holds, so its rows need the longer column.
        static let listNameColumnLoss: CGFloat = 480
        static let icon: CGFloat = 26
        static let iconSmall: CGFloat = 22
        static let iconRadius: CGFloat = 7.5
        static let tick: CGFloat = 18
        static let tickStroke: CGFloat = 1.8
        static let dotBarPitch: CGFloat = 10
        static let dotBarDot: CGFloat = 6
        static let dotBarMax = 46
        static let groupLabel = Font.system(size: 11.5, weight: .regular)
        static let factLabel = Font.system(size: 12, weight: .regular)
        static let factValue = Font.system(size: 13.5, weight: .medium)
        static let figure = Font.custom(RoomDS.displayFamilyName, fixedSize: 22).weight(.medium)
        static let planHeight: CGFloat = 226
        /// The shortest the Disk Map may get when notices and chips share a small window with it.
        static let mapMinHeight: CGFloat = 140
        static let planGap: CGFloat = 6
        static let planRadius: CGFloat = 14
        static let planPad: CGFloat = 12
        static let planPitch: CGFloat = 15
        static let planDotsTop: CGFloat = 56
        static let planMinFreeWidth: CGFloat = 104
        static let mapTileRadius: CGFloat = 12
        static let toastHeight: CGFloat = 40
        static let toastBottom: CGFloat = Dock.reserve + 6
        static let toastHold: Duration = .seconds(6)
        static let sheetWidth: CGFloat = 420
        static let sheetRadius: CGFloat = 22
        static let ctaMinWidth: CGFloat = 108
        static let sheetPad: CGFloat = 24
        static let sheetPadBottom: CGFloat = 18
        static let sheetRow: CGFloat = 30
        static let sheetTop: CGFloat = 104
        static let sheetTitle = Font.custom(RoomDS.displayFamilyName, fixedSize: 26).weight(.medium)
        static let commandWidth: CGFloat = 440
        static let commandRadius: CGFloat = 18
        static let commandTop: CGFloat = 92
        static let commandField = Font.system(size: 17, weight: .regular)
        static let commandRow: CGFloat = 36
        static let commandIcon: CGFloat = 18
        static let commandListMax: CGFloat = 300
        static let scrim = 0.16
        static let scrimDark = 0.4
        // The pane (mockup `.pane`): bar, then the headline 34 below it
        static let switchWidth: CGFloat = 36
        static let switchHeight: CGFloat = 22
        static let paneTop: CGFloat = 9
        static let paneLeading: CGFloat = 30
        static let paneTrailing: CGFloat = 44
        static let paneBottom: CGFloat = 36
        static let barHeight: CGFloat = 34
        static let chipFont = Font.system(size: 12, weight: .regular).monospacedDigit()
        static let chipDot: CGFloat = 6
        static let chipPadH: CGFloat = 11
        // Content arrival on a screen change: 8 pt rise, 3 pt blur, 300 ms ease-out-quint, 30 ms apart, 18 at most
        static let enterRise: CGFloat = 8
        static let enterBlur: CGFloat = 3
        nonisolated static let enterStep: TimeInterval = 0.03
        nonisolated static let enterCap = 18
    }
}

extension RoomTokens.Ink {
    /// The quiet third ink (group headings, values at rest). Increase Contrast lifts it to full ink.
    static let tertiary = Color.room(RoomDS.Swatch("color.product.ink3",
        light: .init(0x8A9296, 1), dark: .init(0x71797D, 1),
        lightHC: .init(0x111314, 1), darkHC: .init(0xFFFFFF, 1)), name: "room.ink3")
}

extension RoomTokens.Surface {
    /// The selection pill and the highlighted command row: near-white glass in light, a lift in dark.
    static let pill = Color.room(RoomDS.Swatch("color.product.pill",
        light: .init(0xFFFFFF, 0.95), dark: .init(0xFFFFFF, 0.09),
        lightHC: .init(0xFFFFFF, 1), darkHC: .init(0xFFFFFF, 0.16)), name: "room.pill")
    /// Quiet glyph tiles and the empty part of meters.
    static let tile = Color.room(RoomDS.Swatch("color.product.tile",
        light: .init(0x1F2224, 0.06), dark: .init(0xF3F5F6, 0.07),
        lightHC: .init(0x1F2224, 0.12), darkHC: .init(0xF3F5F6, 0.14)), name: "room.tile")
    static let pillShadow = Color.room(RoomDS.Swatch("color.product.pillShadow",
        light: .init(0x000000, 0.12), dark: .init(0x000000, 0.3),
        lightHC: .init(0x000000, 0.2), darkHC: .init(0x000000, 0.4)), name: "room.pill.shadow")
    static let scrim = Color.room(RoomDS.Swatch("color.product.scrim",
        light: .init(0x14181A, 0.16), dark: .init(0x000000, 0.4),
        lightHC: .init(0x14181A, 0.3), darkHC: .init(0x000000, 0.55)), name: "room.scrim")
}

extension RoomTokens.Motion {
    /// The nav-v3 UI spring: about 260 ms, critically damped (no overshoot).
    static let ui = Animation.spring(response: 0.26, dampingFraction: 1)
    /// The finished check and the counted dots: the only bounce in navigation.
    static let check = Animation.spring(response: 0.3, dampingFraction: 0.6)
    /// Ring fill between progress reports.
    static let ring = Animation.spring(response: 0.42, dampingFraction: 1)
    /// Rooms on the plan and the Disk Map grow and shrink slowly so a move reads as a change, not a jump.
    static let room = Animation.spring(response: 0.7, dampingFraction: 1)
    /// Sidebar labels and values fading as the rail folds (mockup `transition: opacity 160ms`).
    static let labels = Animation.easeOut(duration: 0.16)
    /// The mockup's `--eo` curve, cubic-bezier(.23, 1, .32, 1): press feedback, ticks, content arrival.
    nonisolated static let easeOutQuint = UnitCurve.bezier(startControlPoint: .init(x: 0.23, y: 1),
                                                         endControlPoint: .init(x: 0.32, y: 1))
    static func eo(_ seconds: TimeInterval) -> Animation { .timingCurve(easeOutQuint, duration: seconds) }
    /// Content arrival on a screen change (mockup `enter()`): 300 ms on `--eo`.
    static let enter = eo(0.3)
    /// A number that changes in place: a short blur (mockup `say()`), 200 ms on `--eo`.
    static let say = eo(0.2)
    /// The headline swap (mockup `paint()`): 180 ms on `--eo`.
    static let headlineSwap = eo(0.18)
    /// Peek and command bar glass arriving: 220 / 280 ms UI spring, opacity 140 / 160 ms.
    static let peek = Animation.spring(response: 0.22, dampingFraction: 1)
    static let glass = Animation.spring(response: 0.28, dampingFraction: 1)
    static let peekOut = Animation.easeOut(duration: 0.14)
    static let glassFade = Animation.easeOut(duration: 0.16)
    /// The scrim behind the command bar and review sheet: 200 ms.
    static let scrim = Animation.easeOut(duration: 0.2)
    /// The Disk Map zoom (mockup `zoom()`): 300 ms on `--eo`.
    static let zoom = eo(0.3)
    /// Press feedback: 100 ms on `--eo`.
    static let press = eo(0.1)
    /// Hover washes: 120 ms.
    static let hover = Animation.easeOut(duration: 0.12)
}

extension RoomTokens.Surface {
    /// The sidebar panel glass (mockup `--glass`): white 62 % in light, a raised graphite in dark.
    static let glass = Color.room(RoomDS.Swatch("color.product.glass",
        light: .init(0xFFFFFF, 0.62), dark: .init(0x282B2E, 0.72),
        lightHC: .init(0xFFFFFF, 0.9), darkHC: .init(0x282B2E, 0.95)), name: "room.glass")
    /// The glass top highlight (mockup `--glass-edge`).
    static let glassEdge = Color.room(RoomDS.Swatch("color.product.glassEdge",
        light: .init(0xFFFFFF, 0.9), dark: .init(0xFFFFFF, 0.10),
        lightHC: .init(0xFFFFFF, 1), darkHC: .init(0xFFFFFF, 0.2)), name: "room.glass.edge")
    static let panelShadow = Color.room(RoomDS.Swatch("color.product.panelShadow",
        light: .init(0x000000, 0.12), dark: .init(0x000000, 0.35),
        lightHC: .init(0x000000, 0.2), darkHC: .init(0x000000, 0.45)), name: "room.panel.shadow")
    /// Stand-in icon tiles: the glyph, the hairline and the drop.
    static let onTile = Color.room(light: 0xFFFFFF, dark: 0xFFFFFF, name: "room.tile.on")
    static let tileEdge = Color.room(light: 0x000000, dark: 0x000000, alphaLight: 0.14, alphaDark: 0.3, name: "room.tile.edge")
    static let tileShadow = Color.room(light: 0x000000, dark: 0x000000, alphaLight: 0.12, alphaDark: 0.3, name: "room.tile.shadow")
    /// Sheets, the command bar and the toast (mockup `.pal`, `.sheet`, `.toast`).
    static let sheetGlass = Color.room(RoomDS.Swatch("color.product.sheetGlass",
        light: .init(0xFAFBFC, 0.97), dark: .init(0x26292C, 0.97),
        lightHC: .init(0xFFFFFF, 1), darkHC: .init(0x26292C, 1)), name: "room.sheet.glass")
    static let toastGlass = Color.room(RoomDS.Swatch("color.product.toastGlass",
        light: .init(0xFFFFFF, 0.92), dark: .init(0x34383B, 0.94),
        lightHC: .init(0xFFFFFF, 1), darkHC: .init(0x34383B, 1)), name: "room.toast.glass")
}

extension RoomTokens {
    /// Clean Up's picture: rooms of dots, and the dots that fly into the space you get back.
    enum Sort {
        nonisolated static let stageSpace = "RoomSortStage"
        static let previewWidth: CGFloat = 420
        static let previewHeight: CGFloat = 300
        static let previewMinHeight: CGFloat = 146
        static let previewInset: CGFloat = 12
        static let finishedWidth: CGFloat = 310
        static let wideStage: CGFloat = 760
        static let pileWidth: CGFloat = 250
        static let pilePadding: CGFloat = 16
        static let compactPileHeight: CGFloat = 112
        static let compactDetailsHeight: CGFloat = 294
        static let wideDetailsHeight: CGFloat = 136
        static let folderTile: CGFloat = 96
        static let folderCaptionSpace: CGFloat = 46
        static let dotDiameter: CGFloat = 5
        static let goalLabelHeight: CGFloat = 16
        static let dotHeight: CGFloat = 58
        static let compactDotHeight: CGFloat = 30
        static let closeTarget: CGFloat = 32
        static let choiceHeight: CGFloat = 38
        static let dragStart: CGFloat = 8
        static let swipeThreshold: CGFloat = 64
        static let dragTravel: CGFloat = 0.7
        static let flightScale: CGFloat = 0.24
        /// How far a chosen card goes while it fades.
        static let cardExit: CGFloat = 48
        /// What One by one shows around the preview: the card's words, the choices and the line below them.
        static let cardDetailsHeight: CGFloat = 212
    }

    enum CleanUp {
        static let flight: TimeInterval = 0.62
        /// Between one dot leaving and the next.
        static let flightStep: TimeInterval = 0.0022
        static let flightCurve = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.23, y: 1), endControlPoint: UnitPoint(x: 0.32, y: 1))
        static let flightLift: CGFloat = 18
        static let flightLiftStep: CGFloat = 7
        /// How near its place a returning dot starts to fade.
        static let fade: CGFloat = 60
        /// What stays is drawn back, so what could go leads.
        static let staying: Double = 0.3
        static let wash: Double = 0.13
        static let washHover: Double = 0.22
        /// Clean Up's rooms: what is staying sits back, what is ticked comes forward.
        static let washIdle: Double = 0.07
        static let washTicked: Double = 0.2
        static let tick: CGFloat = 14
        static let dash: [CGFloat] = [5, 5]
        static let minHeight: CGFloat = 220
        static let switchWidth: CGFloat = 210
        static let readout: CGFloat = 22
        static let places: CGFloat = 380
        static let wayGlyph: CGFloat = 40
        static let wayDot: CGFloat = 4.6
        static let wayHeight: CGFloat = 64
        /// The panel beside the list: a share of the width, between two sizes.
        nonisolated static let panelShare: CGFloat = 0.28
        nonisolated static let panelWidths: ClosedRange<CGFloat> = 224...272
        nonisolated static func panelWidth(in width: CGFloat) -> CGFloat {
            min(panelWidths.upperBound, max(panelWidths.lowerBound, (width * panelShare).rounded()))
        }
        nonisolated static let ringSides: ClosedRange<CGFloat> = 120...216
        /// The ring gives way to what stands above and below it, down to its smallest size.
        nonisolated static func ringSide(in area: CGSize, besides: CGFloat) -> CGFloat {
            min(area.width, ringSides.upperBound, max(ringSides.lowerBound, area.height - besides))
        }
        /// The ring's line as a share of its side, and how much of the hole its words may fill.
        static let ringStroke: CGFloat = 0.105
        static let ringWords: CGFloat = 0.62
        /// A smaller ring has smaller words, so they stay clear of its line.
        static func ringFigure(in side: CGFloat) -> Font {
            Font.custom(RoomDS.displayFamilyName, fixedSize: min(42, side * 0.23)).weight(.medium)
        }
        static func ringCaption(in side: CGFloat) -> Font {
            side < 160 ? RoomTokens.Typography.caption : RoomTokens.Typography.bodyStrong
        }
        static let ringMark: CGFloat = 42
        static let legendDot: CGFloat = 8
        static let amountPad: CGFloat = 10
        static let stepWidth: CGFloat = 28
        /// How long typing rests before the amount follows it.
        static let typingPause: Duration = .milliseconds(400)
    }

    /// A map beside its list, and the rooms shown before a first scan.
    enum ListPane {
        /// Disk Map's picture is also the way around, so it gets more of the width.
        static let mapShare: CGFloat = 0.60
        static let mapListMin: CGFloat = 320
        /// What a row's size takes at its end.
        static let besideSize: CGFloat = 76
        static let previewMinWidth: CGFloat = 172
    }

    /// The menu-bar popup's disk, as rows of small dots.
    enum Popover {
        static let pitch: CGFloat = 9
        static let dots: CGFloat = 31
    }

    #if !ROOM_APP_STORE
    enum UnusedApps {
        static let width: CGFloat = 584
        static let rowHeight: CGFloat = 50
        static let listHeight = rowHeight * 5
        static let icon: CGFloat = 32
        static let rule: CGFloat = 0.5
        static let figure = Font.custom(RoomDS.displayFamilyName, fixedSize: 34).weight(.medium).monospacedDigit()
    }
    #endif

    /// What a room of dots needs before it says its name, and its size under it.
    enum DotTile {
        static let nameWidth: CGFloat = 88
        static let nameHeight: CGFloat = 30
        static let valueHeight: CGFloat = 48
        static let inlineDotsTop: CGFloat = 36
    }

    /// Where is my space: three or four groups side by side, and one line about the part that is chosen.
    enum SpaceSheet {
        static let width: CGFloat = 820
        static let picture: CGFloat = 340
        static let groupMinimum: CGFloat = 150
        static let roomMinimum: CGFloat = 32
        static let detail: CGFloat = 76
        /// The used space as dots; a low room shows as many of its own as fit.
        static let dots = 380
    }
}
