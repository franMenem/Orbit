import SwiftUI

// ─────────────────────────────────────────────────────────────────────────────
// Palette — the full set of color tokens for one theme.
//
// Two palettes exist: `nocturne` (dark) and `papel` (light). `ThemeStore`
// holds the active one; every `Nocturne.x` token reads from it. Because
// ThemeStore is @Observable, any SwiftUI body that reads a token re-renders
// when the palette is swapped.
// ─────────────────────────────────────────────────────────────────────────────

struct Palette {
    // Grounds & surfaces
    var bg: Color, bgDeep: Color, bgBar: Color, surface: Color, surfaceHi: Color, titlebar: Color
    // Text
    var text: Color, textMuted: Color, textDim: Color, textFaint: Color
    // Lines
    var divider: Color, border: Color, borderHover: Color, rowLine: Color, dashed: Color
    // Accent
    var accent: Color, accentText: Color, accentDeep: Color, accentTint: Color, accentSel: Color
    var urgent: Color
    // Extra semantic tokens
    var fieldBg: Color          // search / input field fill
    var scrim: Color            // modal scrim, effective alpha included
    var strongBorder: Color     // key-cap / timeline bar outlines
    var cardBorder: Color       // card, column and header hairlines
    var cardBorderHi: Color     // issue-card outline
    var sidebarRule: Color      // top rule of the sidebar footer
    var attachmentBorder: Color // attachment row outline
    var onAccent: Color         // foreground on an accent fill
    var pressed: Color          // pressed-button fill
    var shadow: Color           // opaque shadow base color
    var shadowScale: Double     // multiplier applied to the nominal shadow opacity
    // Status
    var statusBacklog: Color, statusTodo: Color, statusInProgress: Color
    var statusDone: Color, statusCancelled: Color
    // Priority
    var prioNone: Color, prioLow: Color, prioMedium: Color, prioHigh: Color, prioUrgent: Color
    // Ramps
    var n100: Color, n200: Color, n300: Color, n400: Color, n500: Color
    var n600: Color, n700: Color, n800: Color, n900: Color
    var a100: Color, a200: Color, a300: Color, a400: Color, a500: Color
    var a600: Color, a700: Color, a800: Color, a900: Color

    var colorScheme: ColorScheme

    // MARK: Nocturne (dark) — exactly the original values

    static let nocturne = Palette(
        bg: Color(hex: "#161826"), bgDeep: Color(hex: "#12131F"), bgBar: Color(hex: "#141623"),
        surface: Color(hex: "#1B1D2B"), surfaceHi: Color(hex: "#20222F"), titlebar: Color(hex: "#1B1D2B"),
        text: Color(hex: "#E9E9ED"), textMuted: Color(hex: "#B2B6CA"),
        textDim: Color(hex: "#75798C"), textFaint: Color(hex: "#4D5060"),
        divider: Color(hex: "#212433"), border: Color(hex: "#262939"), borderHover: Color(hex: "#3F424D"),
        rowLine: Color(hex: "#1A1C29"), dashed: Color(hex: "#2B2E3D"),
        accent: Color(hex: "#9184D9"), accentText: Color(hex: "#B5ABFC"), accentDeep: Color(hex: "#5D5294"),
        accentTint: Color(hex: "#9184D9").opacity(0.14), accentSel: Color(hex: "#9184D9").opacity(0.13),
        urgent: Color(hex: "#E8415B"),
        fieldBg: Color(hex: "#191B28"),
        scrim: Color(hex: "#08090F").opacity(0.45),
        strongBorder: Color(hex: "#2F3240"),
        cardBorder: Color(hex: "#1E2130"),
        cardBorderHi: Color(hex: "#252838"),
        sidebarRule: Color(hex: "#1C1E2B"),
        attachmentBorder: Color(hex: "#232532"),
        onAccent: Color(hex: "#161826"),
        pressed: Color.white.opacity(0.04),
        shadow: .black, shadowScale: 1,
        statusBacklog: Color(hex: "#75798C"), statusTodo: Color(hex: "#CFD3E5"),
        statusInProgress: Color(hex: "#9184D9"), statusDone: Color(hex: "#B5ABFC"),
        statusCancelled: Color(hex: "#595D6C"),
        prioNone: Color(hex: "#4D5060"), prioLow: Color(hex: "#75798C"), prioMedium: Color(hex: "#B2B6CA"),
        prioHigh: Color(hex: "#9184D9"), prioUrgent: Color(hex: "#E8415B"),
        n100: Color(hex: "#F3F5FE"), n200: Color(hex: "#E4E7F5"), n300: Color(hex: "#CFD3E5"),
        n400: Color(hex: "#B2B6CA"), n500: Color(hex: "#9397AB"), n600: Color(hex: "#75798C"),
        n700: Color(hex: "#595D6C"), n800: Color(hex: "#3F424D"), n900: Color(hex: "#292B31"),
        a100: Color(hex: "#F5F4FF"), a200: Color(hex: "#E7E5FE"), a300: Color(hex: "#D2CEFD"),
        a400: Color(hex: "#B5ABFC"), a500: Color(hex: "#968AE0"), a600: Color(hex: "#796CBF"),
        a700: Color(hex: "#5D5294"), a800: Color(hex: "#423A6A"), a900: Color(hex: "#2B2741"),
        colorScheme: .dark
    )

    // MARK: Papel (light)

    static let papel = Palette(
        bg: Color(hex: "#F6F4EF"), bgDeep: Color(hex: "#EFECE5"), bgBar: Color(hex: "#F2EFE9"),
        surface: Color(hex: "#FFFFFF"), surfaceHi: Color(hex: "#FBFAF7"), titlebar: Color(hex: "#EFECE5"),
        text: Color(hex: "#1F1D1A"), textMuted: Color(hex: "#4A463F"),
        textDim: Color(hex: "#6B665E"), textFaint: Color(hex: "#8A847A"),
        divider: Color(hex: "#E2DDD3"), border: Color(hex: "#DCD6CB"), borderHover: Color(hex: "#C9C3B8"),
        rowLine: Color(hex: "#E8E3DA"), dashed: Color(hex: "#C9C3B8"),
        accent: Color(hex: "#C2410C"), accentText: Color(hex: "#B3400B"), accentDeep: Color(hex: "#9A3412"),
        accentTint: Color(hex: "#C2410C").opacity(0.10), accentSel: Color(hex: "#C2410C").opacity(0.08),
        urgent: Color(hex: "#B3261E"),
        fieldBg: Color(hex: "#FFFFFF"),
        scrim: Color(hex: "#1F1D1A").opacity(0.25),
        strongBorder: Color(hex: "#C9C3B8"),
        cardBorder: Color(hex: "#E2DDD3"),
        cardBorderHi: Color(hex: "#DCD6CB"),
        sidebarRule: Color(hex: "#E2DDD3"),
        attachmentBorder: Color(hex: "#E2DDD3"),
        onAccent: Color(hex: "#FFFFFF"),
        pressed: Color.black.opacity(0.04),
        shadow: Color(hex: "#1F1D1A"), shadowScale: 0.22,
        statusBacklog: Color(hex: "#8A847A"), statusTodo: Color(hex: "#1F1D1A"),
        statusInProgress: Color(hex: "#C2410C"), statusDone: Color(hex: "#1F1D1A"),
        statusCancelled: Color(hex: "#A8A196"),
        prioNone: Color(hex: "#C9C3B8"), prioLow: Color(hex: "#8A847A"), prioMedium: Color(hex: "#4A463F"),
        prioHigh: Color(hex: "#1F1D1A"), prioUrgent: Color(hex: "#B3261E"),
        n100: Color(hex: "#1F1D1A"), n200: Color(hex: "#2E2B27"), n300: Color(hex: "#3A3732"),
        n400: Color(hex: "#4A463F"), n500: Color(hex: "#6B665E"), n600: Color(hex: "#77716A"),
        n700: Color(hex: "#8A847A"), n800: Color(hex: "#DCD6CB"), n900: Color(hex: "#ECE8E0"),
        a100: Color(hex: "#431407"), a200: Color(hex: "#7C2D12"), a300: Color(hex: "#9A3412"),
        a400: Color(hex: "#C2410C"), a500: Color(hex: "#D9541A"), a600: Color(hex: "#EA7A45"),
        a700: Color(hex: "#F5A57E"), a800: Color(hex: "#FCD9C4"), a900: Color(hex: "#FFF1E8"),
        colorScheme: .light
    )
}

// MARK: - Theme selection

enum ThemeKind: String, CaseIterable, Identifiable {
    case system, nocturne, papel

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system:   "System"
        case .nocturne: "Nocturne"
        case .papel:    "Papel"
        }
    }

    /// Palette for this theme; `.system` follows `isDark`.
    func palette(isDark: Bool) -> Palette {
        switch self {
        case .nocturne: .nocturne
        case .papel:    .papel
        case .system:   isDark ? .nocturne : .papel
        }
    }

    func palette(systemScheme: ColorScheme) -> Palette {
        palette(isDark: systemScheme == .dark)
    }

    /// Palette from persisted settings, usable before any view or NSApp exists.
    static func storedPalette() -> Palette {
        let defaults = UserDefaults.standard
        let kind = ThemeKind(rawValue: defaults.string(forKey: "theme") ?? "") ?? .system
        let isDark = defaults.string(forKey: "AppleInterfaceStyle") == "Dark"
        return kind.palette(isDark: isDark)
    }
}

/// Holds the active palette. The module's default actor isolation is MainActor
/// (SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor), which is where all SwiftUI body
/// evaluation happens, so the store is implicitly MainActor-isolated.
@Observable
final class ThemeStore {
    static let shared = ThemeStore()
    /// Seeded from UserDefaults so the first frame already uses the right palette.
    var palette: Palette = ThemeKind.storedPalette()
    private init() {}
}
