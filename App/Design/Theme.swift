import SwiftUI
#if DEBUG && os(macOS)
import os
#endif

/// Hermes' visual language: a monochrome canvas where content, not chrome, carries the colour.
nonisolated enum Theme {
    // MARK: Colours
    //
    // The values come from the Elyx design tokens (Palette.swift, generated). These are the
    // names the views use.

    /// The app canvas: pure white or pure black, like ink on paper.
    static let canvas = Palette.canvas
    /// The sidebar's background, a half-step off the canvas.
    static let sidebar = Palette.sidebar
    /// User bubbles, code blocks, chips, cards in the transcript.
    static let surface = Palette.surface
    /// The person's messages in a group chat with bubbles on: a message blue that white text clears
    /// 4.5:1 on, in both modes.
    static let personBubble = Color(
        light: Color(.sRGB, red: 0, green: 0.4, blue: 0.851), dark: Color(.sRGB, red: 0.039, green: 0.4, blue: 0.839),
        increasedContrastLight: Color(.sRGB, red: 0, green: 0.278, blue: 0.62), increasedContrastDark: Color(.sRGB, red: 0, green: 0.318, blue: 0.702)
    )
    /// Pressed rows and nested surfaces.
    static let surfaceRaised = Palette.surfaceRaised
    /// A selected sidebar row: a quiet wash that reads on the vibrant Mac and iPad sidebars (the
    /// design's surface-raised over the sidebar). Increase Contrast deepens it, but in Dark Mode
    /// only so far that a status line in the row (warning orange) keeps 4.5:1 on the Mac's
    /// vibrant sidebar.
    static let rowSelected = Color(
        light: .black.opacity(0.075), dark: .white.opacity(0.11),
        increasedContrastLight: .black.opacity(0.16), increasedContrastDark: .white.opacity(0.15)
    )
    /// A sidebar row under the pointer.
    static let rowHover = Color(light: .black.opacity(0.035), dark: .white.opacity(0.05))
    /// A row's swipe actions. The system draws their symbols white on the tint in both modes, so
    /// ink (white in Dark Mode) hid Read's envelope: the main action is ink in Light Mode and a
    /// raised grey in Dark Mode, the others a quieter grey; white clears 4.5:1 on all of them.
    static let swipeAction = Color(
        light: Color(.sRGB, red: 0.0588, green: 0.0588, blue: 0.0588), dark: Color(.sRGB, red: 0.388, green: 0.388, blue: 0.4),
        increasedContrastLight: .black, increasedContrastDark: Color(.sRGB, red: 0.333, green: 0.333, blue: 0.345)
    )
    static let swipeActionQuiet = Color(
        light: Color(.sRGB, red: 0.431, green: 0.431, blue: 0.451), dark: Color(.sRGB, red: 0.227, green: 0.227, blue: 0.235),
        increasedContrastLight: Color(.sRGB, red: 0.333, green: 0.333, blue: 0.345), increasedContrastDark: Color(.sRGB, red: 0.18, green: 0.18, blue: 0.188)
    )
    static let hairline = Palette.hairline
    static let separator = Palette.separator
    static let primaryText = Palette.textPrimary
    // Both greys clear WCAG AA (4.5:1) on every surface, light and dark, and keep their order:
    // secondary stronger than tertiary.
    static let secondaryText = Palette.textSecondary
    static let tertiaryText = Palette.textTertiary
    /// Placeholders and disabled glyphs.
    static let placeholderText = Palette.textPlaceholder
    /// The monochrome action colour: the one primary action in a group. Not the app's accent;
    /// links and selection stay system blue.
    static let ink = Palette.ink
    static let inkForeground = Palette.onInk
    static let inkForegroundSecondary = Palette.onInkSecondary
    static let success = Palette.success
    /// A switch that's on: the system green, brighter than `success`, which is for text.
    static let switchOn = Palette.switchOn
    static let warning = Palette.warning
    static let danger = Palette.danger
    static let link = Palette.link
    static let controlFill = Palette.controlFill
    static let groupedBackground = Palette.groupedBackground
    static let groupedCell = Palette.groupedCell
    static let sheetBackground = Palette.sheetBackground
    static let sheetCell = Palette.sheetCell
    static let scrim = Palette.scrim
    static let shadow = Palette.shadow
    static let thinkingShimmer = Palette.thinkingShimmer
    static let mediaDim = Palette.mediaDim
    static let successTint = Palette.successTint
    static let successHalo = Palette.successHalo
    static let warningTint = Palette.warningTint
    static let warningHalo = Palette.warningHalo
    /// Degraded or settling by itself: an error that leaves something working
    /// (`docs/errors.md` §2.3). Orange `warning` stays for what needs you.
    static let caution = Palette.caution
    static let cautionTint = Palette.cautionTint
    static let dangerTint = Palette.dangerTint
    static let dangerWash = Palette.dangerWash
    static let dangerBorder = Palette.dangerBorder
    static let dangerHalo = Palette.dangerHalo
    /// Worth knowing, nothing to do: widgets' `info` state (`docs/widgets.md` §9).
    static let info = Palette.info
    static let infoTint = Palette.infoTint
    static let infoHalo = Palette.infoHalo
    /// "Active now" on Bots.
    static let active = Palette.Faces.active

    // MARK: Code syntax tints (Xcode's themes; 4.5:1 on code blocks, 7:1 with Increase Contrast)

    enum Syntax {
        static let plain = Palette.Syntax.plain
        static let keyword = Palette.Syntax.keyword
        static let type = Palette.Syntax.type
        static let string = Palette.Syntax.string
        static let number = Palette.Syntax.number
        static let comment = Palette.Syntax.comment
        static let function = Palette.Syntax.function
        static let property = Palette.Syntax.function
        static let meta = Palette.Syntax.meta
        static let inserted = Palette.Syntax.inserted
        static let deleted = Palette.Syntax.deleted
    }

    // MARK: Typography

    /// Reading sizes for transcripts. macOS has no Dynamic Type and a 13 pt body,
    /// which is too small for long-form chat, so it gets its own scale.
    enum Typography {
        #if os(macOS)
        static let message = Font.system(size: 15)
        static let compactMessage = Font.system(size: 13)
        static let messageLineSpacing: CGFloat = 4
        static let code = Font.system(size: 12.5, design: .monospaced)
        static let inlineCode = Font.system(size: 13, design: .monospaced)
        static let caption = Font.system(size: 12)
        static func heading(_ level: Int) -> Font {
            switch level {
            case 1: .system(size: 22, weight: .bold)
            case 2: .system(size: 19, weight: .semibold)
            case 3: .system(size: 16.5, weight: .semibold)
            default: .system(size: 15, weight: .semibold)
            }
        }
        #else
        static let message = Font.body
        static let compactMessage = Font.subheadline
        static let messageLineSpacing: CGFloat = 3
        static let code = Font.system(.footnote, design: .monospaced)
        static let inlineCode = Font.system(.subheadline, design: .monospaced)
        static let caption = Font.caption
        static func heading(_ level: Int) -> Font {
            switch level {
            case 1: .title2.bold()
            case 2: .title3.weight(.semibold)
            case 3: .headline
            default: .subheadline.weight(.semibold)
            }
        }
        #endif
    }

    // MARK: Metrics

    enum Radius {
        static let bubble: CGFloat = 22
        static let composer: CGFloat = 28
        static let card: CGFloat = 18
        static let code: CGFloat = 14
        static let row: CGFloat = 12
    }

    /// Comfortable reading width for transcripts on wide screens.
    static let readableWidth: CGFloat = 760

    // MARK: Motion

    static let spring = Animation.spring(response: 0.38, dampingFraction: 0.86)
    static let snappy = Animation.spring(response: 0.26, dampingFraction: 0.9)
    static let gentle = Animation.easeInOut(duration: 0.24)
    /// A request or approval card rising out of the composer, or sinking back into it.
    static let cardMotion = Animation.spring(duration: 0.42, bounce: 0.16)

    /// Per-event motion contract (`docs/chat.md` §4a, `blocks/polish-continuity.elyx#motionContractCard`).
    /// Never wrap whole screens in a global spring: each event picks its own curve and Reduce Motion
    /// fallback so transitions stay interruptible and atomic when Reduce Motion is on.
    enum Motion {
        /// Local pressed opacity for rows, cards and buttons (`0 ms` touch-down, zero bounce).
        static let pressedOpacity: Double = 0.6
        /// Minimum hold time before replacing a transient turn-header label (`0.6 s`).
        static let turnHeaderHold: TimeInterval = 0.6
        /// Atomic opacity fade used for cards and popovers under Reduce Motion (zero vertical travel).
        static let reduceMotionCardFade = Animation.easeOut(duration: 0.15)

        /// Touch-down / press: immediate (`0 ms`) local pressed fill, zero bounce.
        static let press: Animation? = nil

        /// Release / cancel: snappy spring (`response: 0.26, damping: 0.90`), instant under Reduce Motion.
        static func release(reduceMotion: Bool) -> Animation? {
            reduceMotion ? nil : Theme.snappy
        }

        /// Press interaction curve: immediate on touch-down, snappy spring on release/cancel.
        static func pressInteraction(isPressed: Bool, reduceMotion: Bool) -> Animation? {
            isPressed ? press : release(reduceMotion: reduceMotion)
        }

        /// Semantic replacement (turn header title, anchor label, headline): `0.24 s` gentle crossfade,
        /// atomic instant swap under Reduce Motion.
        static func replace(reduceMotion: Bool) -> Animation? {
            reduceMotion ? nil : Theme.gentle
        }

        /// Card, popover, or approval arrival: card spring (`duration: 0.42, bounce: 0.16`),
        /// atomic opacity fade with zero travel under Reduce Motion.
        static func cardArrival(reduceMotion: Bool) -> Animation? {
            reduceMotion ? reduceMotionCardFade : Theme.cardMotion
        }

        /// Neutral refusal appearance: `0.24 s` gentle fade with zero shake, atomic under Reduce Motion.
        static func refusal(reduceMotion: Bool) -> Animation? {
            reduceMotion ? nil : Theme.gentle
        }
    }
}

// MARK: - Dynamic colours

nonisolated extension Color {
    /// A colour that resolves differently in light and dark appearances.
    ///
    /// The provider must not be main-actor isolated: SwiftUI resolves colours on its
    /// render thread too.
    /// With Increase Contrast on, the `increasedContrast…` colours are used when given.
    init(light: Color, dark: Color, increasedContrastLight: Color? = nil, increasedContrastDark: Color? = nil) {
        #if os(macOS)
        self.init(nsColor: NSColor(name: nil) { @Sendable appearance in
            let match = appearance.bestMatch(from: [
                .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
            ])
            let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
            let isHighAppearance = match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua
            #if DEBUG
            let isHigh = isHighAppearance || DebugIncreaseContrast.isOn
            #else
            let isHigh = isHighAppearance
            #endif
            let color = isHigh ? (isDark ? increasedContrastDark ?? dark : increasedContrastLight ?? light) : (isDark ? dark : light)
            return NSColor(color)
        })
        #else
        self.init(uiColor: UIColor { @Sendable traits in
            let isDark = traits.userInterfaceStyle == .dark
            let color = traits.accessibilityContrast == .high
                ? (isDark ? increasedContrastDark ?? dark : increasedContrastLight ?? light)
                : (isDark ? dark : light)
            return UIColor(color)
        })
        #endif
    }
}

#if DEBUG && os(macOS)
/// The Increase Contrast colours for a check's run, whatever the Mac's own setting says. AppKit's
/// high-contrast appearance names only work in `bestMatch`: `NSAppearance(named:)` answers them
/// with plain Aqua, so no appearance can ask for these colours. `MacDebugLook` sets it, and a
/// gallery's look (`-HERMES_GALLERY_LOOK light+contrast`) starts with it on, before any colour
/// resolves. It's behind a lock because colours resolve on the render thread too.
nonisolated enum DebugIncreaseContrast {
    private static let state = OSAllocatedUnfairLock(
        initialState: UserDefaults.standard.string(forKey: "HERMES_GALLERY_LOOK")?.contains("contrast") == true)

    static var isOn: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}
#endif

// MARK: - Bot accents

/// The small palette a bot's avatar can wear. Everything else stays monochrome.
nonisolated enum BotAccent: String, CaseIterable, Codable, Sendable, Identifiable {
    case graphite, gold, ember, rose, violet, ocean, mint, lime

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .graphite: Palette.Accents.graphite
        case .gold: Palette.Accents.gold
        case .ember: Palette.Accents.ember
        case .rose: Palette.Accents.rose
        case .violet: Palette.Accents.violet
        case .ocean: Palette.Accents.ocean
        case .mint: Palette.Accents.mint
        case .lime: Palette.Accents.lime
        }
    }

    /// The bottom stop of the avatar's gradient.
    var deep: Color {
        switch self {
        case .graphite: Palette.Accents.graphiteDeep
        case .gold: Palette.Accents.goldDeep
        case .ember: Palette.Accents.emberDeep
        case .rose: Palette.Accents.roseDeep
        case .violet: Palette.Accents.violetDeep
        case .ocean: Palette.Accents.oceanDeep
        case .mint: Palette.Accents.mintDeep
        case .lime: Palette.Accents.limeDeep
        }
    }

    var name: String { rawValue.capitalized }
}
