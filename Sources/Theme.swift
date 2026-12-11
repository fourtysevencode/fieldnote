import SwiftUI

enum Theme: String, CaseIterable, Identifiable {
    case system = "System"
    case graphite = "Graphite"
    case indigo = "Indigo"
    case forest = "Forest"
    case rose = "Rose"
    case daylight = "Daylight"
    case highContrast = "High Contrast"
    case trueBlack = "True Black"

    var id: Self { self }
    var isDark: Bool { self != .daylight && self != .system }

    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .graphite: "moon"
        case .indigo: "sparkles"
        case .forest: "leaf"
        case .rose: "sun.horizon"
        case .daylight: "sun.max"
        case .highContrast: "circle.righthalf.filled"
        case .trueBlack: "moon.fill"
        }
    }
}

enum ChannelColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case blue = "Blue", green = "Green", orange = "Orange", purple = "Purple", red = "Red"

    var id: Self { self }

    var swatch: Color {
        switch self {
        case .blue: .blue
        case .green: .green
        case .orange: .orange
        case .purple: .purple
        case .red: .red
        }
    }
}

enum BlackAccent: String, CaseIterable, Identifiable {
    case lavender = "Lavender"
    case blue = "Sky Blue"
    case mint = "Mint"
    case amber = "Amber"
    case rose = "Rose"
    case silver = "Silver"

    var id: Self { self }

    var colors: (accent: UInt32, button: UInt32, tint: UInt32, border: UInt32) {
        switch self {
        case .lavender: (0xD1BBFF, 0xBFA4FF, 0x20182E, 0x786298)
        case .blue:     (0xA8D7FF, 0x8CC7FB, 0x142331, 0x5686AB)
        case .mint:     (0xA3EACD, 0x86DDB8, 0x10261D, 0x4E9179)
        case .amber:    (0xFFDA90, 0xF9C974, 0x2A1F0E, 0xA07D46)
        case .rose:     (0xFFBFD7, 0xF4A6C6, 0x2F1824, 0xA2637F)
        case .silver:   (0xE1E5ED, 0xCBD1DC, 0x1D2025, 0x797E89)
        }
    }

    var swatch: Color { Palette.color(colors.accent) }
}

struct ThemeColors {
    let ink: UInt32
    let muted: UInt32
    let soft: UInt32
    let accent: UInt32
    let button: UInt32
    let onButton: UInt32
    let sidebar: UInt32
    let list: UInt32
    let paper: UInt32
    let bar: UInt32
    let tint: UInt32
    let hovering: UInt32
    let border: UInt32
    let selectionBorder: UInt32
}

struct Palette {
    let theme: Theme
    private let colors: ThemeColors
    var dark: Bool { theme.isDark }

    init(theme: Theme, systemDark: Bool, blackAccent: BlackAccent = .silver) {
        self.theme = theme == .system ? (systemDark ? .graphite : .daylight) : theme
        let accent = blackAccent.colors
        colors = switch self.theme {
        case .graphite, .system:
            ThemeColors(ink: 0xF3F1F9, muted: 0xBFC0D0, soft: 0xA7A7BA, accent: 0xBDB3FF, button: 0x9481F7, onButton: 0x19142C,
                        sidebar: 0x181921, list: 0x22232E, paper: 0x2B2C38, bar: 0x20212B, tint: 0x3B3754,
                        hovering: 0x313341, border: 0x444657, selectionBorder: 0x7669A6)
        case .indigo:
            ThemeColors(ink: 0xEFEDFD, muted: 0xC4BFE8, soft: 0xAEAAD0, accent: 0xBAA9FF, button: 0xAD96FF, onButton: 0x211637,
                        sidebar: 0x15132B, list: 0x1E1B37, paper: 0x292440, bar: 0x1B1833, tint: 0x3C315D,
                        hovering: 0x332B50, border: 0x51466F, selectionBorder: 0x8577BB)
        case .forest:
            ThemeColors(ink: 0xEDF6EE, muted: 0xB8D1C3, soft: 0xA2BFB0, accent: 0x9BE8BB, button: 0x93D9AD, onButton: 0x10251A,
                        sidebar: 0x111E1A, list: 0x1A2A24, paper: 0x23352D, bar: 0x182822, tint: 0x335045,
                        hovering: 0x2C4539, border: 0x456154, selectionBorder: 0x6EA58B)
        case .rose:
            ThemeColors(ink: 0xF9EEF2, muted: 0xE0BEC9, soft: 0xC9A9B5, accent: 0xFFC0D3, button: 0xF1ABC5, onButton: 0x331324,
                        sidebar: 0x231821, list: 0x30222C, paper: 0x3C2936, bar: 0x2B202A, tint: 0x573747,
                        hovering: 0x4A3240, border: 0x644657, selectionBorder: 0xA36E87)
        case .daylight:
            ThemeColors(ink: 0x262337, muted: 0x5E586D, soft: 0x675E76, accent: 0x50319E, button: 0x6240B3, onButton: 0xFFFFFF,
                        sidebar: 0xE8E1F3, list: 0xF4F0F8, paper: 0xFEFCFF, bar: 0xF4EFF8, tint: 0xEAE0F7,
                        hovering: 0xECE6F3, border: 0xD9D0E4, selectionBorder: 0xC2ADD9)
        case .highContrast:
            ThemeColors(ink: 0xFFFFFF, muted: 0xF5F5F5, soft: 0xE0E0E0, accent: 0xFFE571, button: 0xFFE571, onButton: 0x000000,
                        sidebar: 0x000000, list: 0x111111, paper: 0x060606, bar: 0x101010, tint: 0x292300,
                        hovering: 0x242424, border: 0x858585, selectionBorder: 0xFFE571)
        case .trueBlack:
            ThemeColors(ink: 0xF7F6FA, muted: 0xCDCBD3, soft: 0xB8B5BF, accent: accent.accent, button: accent.button, onButton: 0x101014,
                        sidebar: 0x030303, list: 0x0C0C0C, paper: 0x000000, bar: 0x0B0B0B, tint: accent.tint,
                        hovering: 0x19191C, border: 0x303036, selectionBorder: accent.border)
        }
    }

    var ink: Color { Self.color(colors.ink) }
    var muted: Color { Self.color(colors.muted) }
    var soft: Color { Self.color(colors.soft) }
    var accent: Color { Self.color(colors.accent) }
    var button: Color { Self.color(colors.button) }
    var onButton: Color { Self.color(colors.onButton) }
    var sidebar: Color { Self.color(colors.sidebar) }
    var list: Color { Self.color(colors.list) }
    var paper: Color { Self.color(colors.paper) }
    var bar: Color { Self.color(colors.bar) }
    var tint: Color { Self.color(colors.tint) }
    var hovering: Color { Self.color(colors.hovering) }
    var border: Color { Self.color(colors.border) }
    var selectionBorder: Color { Self.color(colors.selectionBorder) }

    var solidChrome: Bool { theme == .highContrast || theme == .trueBlack }
    var preview: PreviewColors {
        PreviewColors(dark: dark, ink: colors.ink, muted: colors.muted, accent: colors.accent,
                      border: colors.border, tint: colors.tint, code: colors.hovering, paper: colors.paper)
    }

    func folderColor(_ number: Int) -> Color {
        if theme == .highContrast { return accent }
        let lights: [UInt32] = [0x6845B3, 0x934C36, 0x2A7269, 0x386698, 0x9A4070]
        let darks: [UInt32] = [0xBEA0FF, 0xF3A78E, 0x92D1BF, 0x98C1F0, 0xEF9BC2]
        let index = abs(number % lights.count)
        return Self.color(dark ? darks[index] : lights[index])
    }

    static func color(_ rgb: UInt32) -> Color {
        Color(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

struct PreviewColors: Equatable, Sendable {
    let dark: Bool
    let ink: UInt32
    let muted: UInt32
    let accent: UInt32
    let border: UInt32
    let tint: UInt32
    let code: UInt32
    let paper: UInt32

    static func hex(_ value: UInt32) -> String { String(format: "#%06X", value) }
}
