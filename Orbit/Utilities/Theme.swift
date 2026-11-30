import SwiftUI

// ─────────────────────────────────────────────────────────────────────────────
// Nocturne — design-system tokens translated to SwiftUI.
// Source: design_handoff_orbit_redesign/Theme.swift (redesign bundle).
// Rule: no loose hex values in views. Everything comes from here.
//
// Colors are theme-aware: each token reads the active `Palette` from
// `ThemeStore` (see Palette.swift). Because ThemeStore is @Observable, any view
// body that reads a token re-renders when the theme changes. Typography and
// radii are theme-independent.
//
// Integration note: the IssueStatus and IssuePriority colors/glyphs and the
// FadingRule / PriorityBars components live in DesignTokens.swift and
// NocturneComponents.swift respectively (to avoid duplicating declarations
// with the existing design system). This file provides the
// base tokens (colors, typography, radii, elevation) and the reusable
// pieces that don't collide with those two files.
// ─────────────────────────────────────────────────────────────────────────────

enum Nocturne {

    private static var p: Palette { ThemeStore.shared.palette }

    // MARK: Grounds & surfaces

    static var bg: Color          { p.bg }         // content column
    static var bgDeep: Color      { p.bgDeep }     // sidebar, detail panel
    static var bgBar: Color       { p.bgBar }      // filter bar
    static var surface: Color     { p.surface }    // cards, sheets, row hover
    static var surfaceHi: Color   { p.surfaceHi }  // card hover
    static var titlebar: Color    { p.titlebar }

    // MARK: Text

    static var text: Color        { p.text }
    static var textMuted: Color   { p.textMuted }
    static var textDim: Color     { p.textDim }
    static var textFaint: Color   { p.textFaint }

    // MARK: Lines

    static var divider: Color     { p.divider }      // between columns
    static var border: Color      { p.border }       // control border
    static var borderHover: Color { p.borderHover }
    static var rowLine: Color     { p.rowLine }      // between table rows
    static var dashed: Color      { p.dashed }       // empty states

    // MARK: Accent

    static var accent: Color      { p.accent }
    static var accentText: Color  { p.accentText }   // text on the ground color
    static var accentDeep: Color  { p.accentDeep }   // bullets, small marks
    static var accentTint: Color  { p.accentTint }   // hover outline
    static var accentSel: Color   { p.accentSel }    // selected row

    /// The only saturated color outside the accent — reserved for Urgent priority.
    static var urgent: Color      { p.urgent }

    // MARK: Semantic extras

    static var fieldBg: Color          { p.fieldBg }           // search / input field fill
    static var scrim: Color            { p.scrim }             // modal scrim (alpha included)
    static var strongBorder: Color     { p.strongBorder }      // key-cap / bar outlines
    static var cardBorder: Color       { p.cardBorder }        // card, column, header hairlines
    static var cardBorderHi: Color     { p.cardBorderHi }      // issue-card outline
    static var sidebarRule: Color      { p.sidebarRule }       // sidebar footer top rule
    static var attachmentBorder: Color { p.attachmentBorder }  // attachment row outline
    static var onAccent: Color         { p.onAccent }          // foreground on an accent fill
    static var pressed: Color          { p.pressed }           // pressed-button fill

    /// Shadow color for a nominal (dark-theme) `opacity`; light themes scale it down.
    static func shadow(_ opacity: Double) -> Color {
        p.shadow.opacity(opacity * p.shadowScale)
    }

    // MARK: Ramps (Nocturne, OKLCH on a single luminosity scale; inverted in light themes)

    enum Neutral {
        private static var p: Palette { ThemeStore.shared.palette }
        static var n100: Color { p.n100 }
        static var n200: Color { p.n200 }
        static var n300: Color { p.n300 }
        static var n400: Color { p.n400 }
        static var n500: Color { p.n500 }
        static var n600: Color { p.n600 }
        static var n700: Color { p.n700 }
        static var n800: Color { p.n800 }
        static var n900: Color { p.n900 }
    }

    enum Accent {
        private static var p: Palette { ThemeStore.shared.palette }
        static var a100: Color { p.a100 }
        static var a200: Color { p.a200 }
        static var a300: Color { p.a300 }
        static var a400: Color { p.a400 }
        static var a500: Color { p.a500 }
        static var a600: Color { p.a600 }
        static var a700: Color { p.a700 }
        static var a800: Color { p.a800 }
        static var a900: Color { p.a900 }
    }

    // MARK: Type

    enum Font_ {
        // Inter is bundled in Orbit/Fonts (400/500/600, static TTFs) and
        // registered via INFOPLIST_KEY_ATSApplicationFontsPath. The PostScript
        // names of those TTFs are Inter-Regular / Inter-Medium /
        // Inter-SemiBold; any other requested weight falls back to the closest
        // of those three.
        static func inter(_ size: CGFloat, _ weight: SwiftUI.Font.Weight = .regular) -> SwiftUI.Font {
            .custom(postScriptName(for: weight), size: size)
        }

        private static func postScriptName(for weight: SwiftUI.Font.Weight) -> String {
            switch weight {
            case .black, .heavy, .bold, .semibold:
                return "Inter-SemiBold"
            case .medium:
                return "Inter-Medium"
            default:
                return "Inter-Regular"
            }
        }
        static let projectTitle = inter(21, .medium)
        static let issueTitle   = inter(19, .medium)
        static let rowTitle     = inter(13.5, .medium)
        static let body         = inter(13)
        static let control      = inter(12.5)
        static let meta         = inter(11)
        static let chip         = inter(10.5)
        static let sectionCaps  = inter(10.5, .medium)   // + tracking(0.1em) + uppercase
    }

    // MARK: Radii — extiende DS.Radius

    enum Radius {
        static let chip: CGFloat    = 4
        static let control: CGFloat = 7
        static let row: CGFloat     = 8
        static let column: CGFloat  = 10
        static let window: CGFloat  = 12
        static let sheet: CGFloat   = 14
    }

    // MARK: Elevation — border + ambient darkness, never stacked shadows

    struct Elevation: ViewModifier {
        enum Level { case card, sheet, window }
        let level: Level
        func body(content: Content) -> some View {
            switch level {
            case .card:
                content.overlay(RoundedRectangle(cornerRadius: Radius.column)
                    .stroke(Nocturne.cardBorder, lineWidth: 1))
            case .sheet:
                content
                    .overlay(RoundedRectangle(cornerRadius: Radius.sheet)
                        .stroke(Neutral.n800, lineWidth: 1))
                    .shadow(color: Nocturne.shadow(0.55), radius: 25, y: 20)
            case .window:
                content
                    .overlay(RoundedRectangle(cornerRadius: Radius.window)
                        .stroke(Nocturne.strongBorder, lineWidth: 1))
                    .shadow(color: Nocturne.shadow(0.6), radius: 35, y: 30)
            }
        }
    }
}

extension View {
    func nocturneElevation(_ level: Nocturne.Elevation.Level) -> some View {
        modifier(Nocturne.Elevation(level: level))
    }

    /// System selection mark: faint background + 2px accent bar.
    func nocturneSelected(_ on: Bool, radius: CGFloat = Nocturne.Radius.row) -> some View {
        self.background(alignment: .leading) {
            if on {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: radius).fill(Nocturne.accentSel)
                    Rectangle().fill(Nocturne.accent).frame(width: 2)
                }
            }
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Piezas reutilizables
// ─────────────────────────────────────────────────────────────────────────────

/// System primary button: accent outline, never filled.
struct OutlineAccentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Nocturne.Font_.control.weight(.medium))
            .foregroundStyle(Nocturne.accentText)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: Nocturne.Radius.row)
                    .fill(configuration.isPressed ? Nocturne.accentTint : .clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Nocturne.Radius.row)
                    .stroke(Nocturne.accent, lineWidth: 1)
            )
    }
}

// Note: `NocturneLabelChip` was removed from here — it duplicated
// `Views/Labels/LabelChip.swift`, which already implements exactly this shape
// (12.5% background, 33% border, pill radius, 10.5pt) and is the component the
// rest of the app already integrates with (IssueRow, IssueCard, LabelManagerView,
// IssueDetailView).

/// Progress ring for the project header.
struct ProgressRing: View {
    let fraction: Double
    var size: CGFloat = 26
    var body: some View {
        ZStack {
            Circle().stroke(Nocturne.Neutral.n900, lineWidth: 4)
            Circle()
                .trim(from: 0, to: max(0, min(1, fraction)))
                .stroke(Nocturne.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
    }
}

/// Section header in small caps.
struct SectionCaps: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(Nocturne.Font_.sectionCaps)
            .tracking(1.05)
            .foregroundStyle(Nocturne.Neutral.n700)
    }
}
