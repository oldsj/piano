import SwiftUI

extension Color {
    /// 0xRRGGBB. The art is drawn in code, so its colours live here, in this package.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

extension PlayerColor {
    /// The colour a player's name chip and stars use. Bright enough for both worlds.
    public var color: Color {
        switch self {
        case .coral: Color(hex: 0xFF7A66)
        case .amber: Color(hex: 0xFFB84D)
        case .lime: Color(hex: 0xA6E05A)
        case .teal: Color(hex: 0x3DD6C6)
        case .sky: Color(hex: 0x62B6FF)
        case .violet: Color(hex: 0xA58BFF)
        case .rose: Color(hex: 0xFF7DB8)
        case .silver: Color(hex: 0xC9D3E0)
        }
    }
}

/// How a world looks and what it calls things. All the art is drawn in code.
public struct WorldTheme: Sendable {
    public var id: WorldID
    public var name: String
    public var tagline: String
    /// What a song is called here: "mission", "room".
    public var songNoun: String
    public var songNounPlural: String
    public var finishedTitle: String

    public var backgroundTop: Color
    public var backgroundBottom: Color
    public var surface: Color
    public var surfaceStroke: Color
    public var text: Color
    public var secondaryText: Color
    public var accent: Color
    public var accentGlow: Color
    public var star: Color
    public var titleFont: Font
    public var bodyFont: Font

    public var keyboard: KeyboardPalette
    public var lane: LanePalette

    public var songNounCapitalized: String { songNoun.prefix(1).uppercased() + songNoun.dropFirst() }
    public var songNounPluralCapitalized: String { songNounPlural.prefix(1).uppercased() + songNounPlural.dropFirst() }

    public static func theme(for id: WorldID) -> WorldTheme {
        switch id {
        case .starforge: .starforge
        case .frostspire: .frostspire
        }
    }

    /// Sci-fi armour and a ring-world: deep blues, teal and orange glows.
    public static let starforge = WorldTheme(
        id: .starforge, name: "Starforge", tagline: "Chart a course. The stars are waiting.",
        songNoun: "mission", songNounPlural: "missions", finishedTitle: "Mission complete",
        backgroundTop: Color(hex: 0x030814), backgroundBottom: Color(hex: 0x0B2C4D),
        surface: Color(hex: 0x0A1F38, opacity: 0.82), surfaceStroke: Color(hex: 0x2FD0C0, opacity: 0.7),
        text: Color(hex: 0xE8F4FF), secondaryText: Color(hex: 0x8FB4D1),
        accent: Color(hex: 0x2FD0C0), accentGlow: Color(hex: 0xFF8A2B), star: Color(hex: 0xFFA845),
        titleFont: .system(.title, design: .default, weight: .heavy).width(.expanded),
        bodyFont: .system(.body, design: .default, weight: .medium).width(.expanded),
        keyboard: KeyboardPalette(
            whiteTop: Color(hex: 0xE9F1F8), whiteBottom: Color(hex: 0xBFD0DE),
            blackTop: Color(hex: 0x14202E), blackBottom: Color(hex: 0x05090F),
            edge: Color(hex: 0x0A1626), label: Color(hex: 0x41566B), blackLabel: Color(hex: 0xA9C3D8),
            target: Color(hex: 0x2FD0C0), correct: Color(hex: 0x7BE495), nudge: Color(hex: 0xFFB05A),
            hint: Color(hex: 0xFF8A2B)),
        lane: LanePalette(
            note: Color(hex: 0x2FD0C0), noteDeep: Color(hex: 0x127F8C), played: Color(hex: 0x5C7C96),
            target: Color(hex: 0xFF8A2B), guide: Color(hex: 0x6FA6D6), hitLine: Color(hex: 0xFF8A2B),
            label: Color(hex: 0x031014)))

    /// An ice castle in the mountains: pale blues, white and violet.
    public static let frostspire = WorldTheme(
        id: .frostspire, name: "Frostspire", tagline: "Up the mountain, room by room.",
        songNoun: "room", songNounPlural: "rooms", finishedTitle: "Room unlocked",
        backgroundTop: Color(hex: 0x1D2252), backgroundBottom: Color(hex: 0x9CBEE8),
        surface: Color(hex: 0xF4F9FF, opacity: 0.16), surfaceStroke: Color(hex: 0xFFFFFF, opacity: 0.5),
        text: Color(hex: 0xF7FBFF), secondaryText: Color(hex: 0xD3E2F7),
        accent: Color(hex: 0xB9A6FF), accentGlow: Color(hex: 0xBFE6FF), star: Color(hex: 0xE3F4FF),
        titleFont: .system(.title, design: .serif, weight: .semibold),
        bodyFont: .system(.body, design: .serif, weight: .regular),
        keyboard: KeyboardPalette(
            whiteTop: Color(hex: 0xFFFFFF), whiteBottom: Color(hex: 0xD6E6F8),
            blackTop: Color(hex: 0x2A2F66), blackBottom: Color(hex: 0x12153A),
            edge: Color(hex: 0x6E86B8), label: Color(hex: 0x5A6D96), blackLabel: Color(hex: 0xC9D3FF),
            target: Color(hex: 0x8F7BFF), correct: Color(hex: 0x6FDCC3), nudge: Color(hex: 0xFFC27A),
            hint: Color(hex: 0x7A5CFF)),
        lane: LanePalette(
            note: Color(hex: 0xB9A6FF), noteDeep: Color(hex: 0x6C5BD1), played: Color(hex: 0x8FA6CF),
            target: Color(hex: 0xFFFFFF), guide: Color(hex: 0xE3F0FF), hitLine: Color(hex: 0xFFFFFF),
            label: Color(hex: 0x1B1A4A)))
}

public struct KeyboardPalette: Sendable {
    public var whiteTop, whiteBottom, blackTop, blackBottom: Color
    public var edge: Color
    public var label, blackLabel: Color
    /// The key to play next.
    public var target: Color
    /// A key that was played right.
    public var correct: Color
    /// A key that was not the one: a soft warm tone, never red.
    public var nudge: Color
    /// The hint pulse.
    public var hint: Color
}

public struct LanePalette: Sendable {
    public var note, noteDeep, played, target: Color
    public var guide, hitLine: Color
    /// Note-name text on a note.
    public var label: Color
}
