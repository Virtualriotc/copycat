import AppKit
import SwiftUI

public enum ThemeMode: String, CaseIterable, Identifiable, Sendable {
    case light
    case dark

    public var id: String { rawValue }
    public var label: String { self == .light ? "Light" : "Dark" }
}

/// Pixel-exact reverse-engineered Dream (`dreaminbox.ai`) Light + Dark design tokens.
/// Source: DESIGN.md extracted from Dream's shipped renderer/src/styles.css + App.css.
public struct DreamPalette: Sendable {
    public let isDark: Bool
    public let fluid: FluidUIConfig

    // Surfaces
    public let paper: Color
    public let appBg: Color
    public let appSurface: Color
    public let appRaised: Color
    public let appSelected: Color

    // Hairlines & washes
    public let line: Color
    public let lineSubtle: Color
    public let lineStrong: Color
    public let wash: Color
    public let washStrong: Color
    public let sidebarActive: Color
    public let rowHover: Color
    public let rowSelected: Color

    // Typography hierarchy
    public let text: Color
    public let dim: Color
    public let faint: Color

    // Semantic accents
    public let accent: Color
    public let accentSoft: Color
    public let accentText: Color
    public let success: Color
    public let successSoft: Color
    public let danger: Color
    public let dangerSoft: Color

    // Primary solid button
    public let primaryButtonBg: Color
    public let primaryButtonFg: Color

    // Brand glyph colors (strictly kept to icon marks)
    public let brandClaude: Color
    public let brandTeams: Color
    public let brandOutlook: Color
    public let brandOrca: Color
    public let brandWhatsApp: Color
    public let brandGmail: Color

    // Priority bar colors
    public let barTrack: Color
    public let barActive: Color

    // Surface shadow
    public let cardShadow: Color
    public let paletteShadow: Color

    // Window backing NSColor for seamless traffic-light chrome
    public let windowSurfaceNSColor: NSColor

    public static let light = DreamPalette(
        isDark: false,
        fluid: .default,
        paper: Color(hex: 0xF7F5F0),
        appBg: Color(hex: 0xFEFEFE),
        appSurface: Color(hex: 0xF8F8FA),
        appRaised: Color(hex: 0xFFFFFF),
        appSelected: Color(hex: 0xEAEEF7),
        line: Color(red: 17 / 255, green: 25 / 255, blue: 48 / 255, opacity: 0.08),
        lineSubtle: Color(red: 17 / 255, green: 25 / 255, blue: 48 / 255, opacity: 0.045),
        lineStrong: Color(red: 17 / 255, green: 25 / 255, blue: 48 / 255, opacity: 0.14),
        wash: Color(red: 17 / 255, green: 25 / 255, blue: 48 / 255, opacity: 0.04),
        washStrong: Color(red: 17 / 255, green: 25 / 255, blue: 48 / 255, opacity: 0.08),
        sidebarActive: Color(red: 22 / 255, green: 23 / 255, blue: 27 / 255, opacity: 0.055),
        rowHover: Color(red: 22 / 255, green: 23 / 255, blue: 27 / 255, opacity: 0.032),
        rowSelected: Color(red: 22 / 255, green: 23 / 255, blue: 27 / 255, opacity: 0.05),
        text: Color(hex: 0x12182A),
        dim: Color(hex: 0x454D62),
        faint: Color(hex: 0x616883),
        accent: Color(hex: 0xEE6018),
        accentSoft: Color(red: 238 / 255, green: 96 / 255, blue: 24 / 255, opacity: 0.10),
        accentText: Color(hex: 0xB8470F),
        success: Color(hex: 0x2E8540),
        successSoft: Color(red: 46 / 255, green: 133 / 255, blue: 64 / 255, opacity: 0.10),
        danger: Color(hex: 0xA63D2A),
        dangerSoft: Color(red: 200 / 255, green: 70 / 255, blue: 50 / 255, opacity: 0.08),
        primaryButtonBg: Color(hex: 0x16171B),
        primaryButtonFg: Color.white,
        brandClaude: Color(hex: 0xD97757),
        brandTeams: Color(hex: 0x5B5FC7),
        brandOutlook: Color(hex: 0x0F6CBD),
        brandOrca: Color(hex: 0x12182A),
        brandWhatsApp: Color(hex: 0x1F9D55),
        brandGmail: Color(hex: 0xD93025),
        barTrack: Color(red: 22 / 255, green: 23 / 255, blue: 27 / 255, opacity: 0.16),
        barActive: Color(hex: 0x4F5159),
        cardShadow: Color(red: 16 / 255, green: 18 / 255, blue: 27 / 255, opacity: 0.10),
        paletteShadow: Color(red: 40 / 255, green: 20 / 255, blue: 10 / 255, opacity: 0.22),
        windowSurfaceNSColor: NSColor(calibratedRed: 0.973, green: 0.973, blue: 0.980, alpha: 1.0)
    )

    public static let dark = DreamPalette(
        isDark: true,
        fluid: .default,
        paper: Color(hex: 0x24262A),
        appBg: Color(hex: 0x1A1C1F),
        appSurface: Color(hex: 0x222428),
        appRaised: Color(hex: 0x2B2E33),
        appSelected: Color(hex: 0x30333A),
        line: Color.white.opacity(0.10),
        lineSubtle: Color.white.opacity(0.06),
        lineStrong: Color.white.opacity(0.19),
        wash: Color.white.opacity(0.065),
        washStrong: Color.white.opacity(0.13),
        sidebarActive: Color.white.opacity(0.08),
        rowHover: Color.white.opacity(0.04),
        rowSelected: Color.white.opacity(0.065),
        text: Color(hex: 0xEDEEF0),
        dim: Color(hex: 0xC1C5CC),
        faint: Color(hex: 0x969BA4),
        accent: Color(hex: 0xEE6018),
        accentSoft: Color(red: 238 / 255, green: 96 / 255, blue: 24 / 255, opacity: 0.15),
        accentText: Color(hex: 0xF49260),
        success: Color(hex: 0x7BC47F),
        successSoft: Color(red: 123 / 255, green: 196 / 255, blue: 127 / 255, opacity: 0.12),
        danger: Color(hex: 0xF87171),
        dangerSoft: Color(red: 248 / 255, green: 113 / 255, blue: 113 / 255, opacity: 0.14),
        primaryButtonBg: Color(hex: 0xEDEEF0),
        primaryButtonFg: Color(hex: 0x1A1C1F),
        brandClaude: Color(hex: 0xD97757),
        brandTeams: Color(hex: 0x7B83EB),
        brandOutlook: Color(hex: 0x4BA0E8),
        brandOrca: Color(hex: 0xEDEEF0),
        brandWhatsApp: Color(hex: 0x4ADE80),
        brandGmail: Color(hex: 0xF87171),
        barTrack: Color.white.opacity(0.19),
        barActive: Color(hex: 0xEDEEF0),
        cardShadow: Color.black.opacity(0.38),
        paletteShadow: Color.black.opacity(0.55),
        windowSurfaceNSColor: NSColor(calibratedRed: 0.133, green: 0.141, blue: 0.157, alpha: 1.0)
    )

    public static func forMode(_ mode: ThemeMode, fluid: FluidUIConfig = .default) -> DreamPalette {
        let base = mode == .dark ? dark : light
        return base.applying(fluid: fluid)
    }

    public var cardRadius: CGFloat {
        switch fluid.cornerStyle {
        case .sharp: 5
        case .standard: 9
        case .soft: 13
        }
    }

    public var modalRadius: CGFloat {
        switch fluid.cornerStyle {
        case .sharp: 7
        case .standard: 12
        case .soft: 16
        }
    }

    public var infoText: Color {
        isDark ? Color(hex: 0x93C5FD) : Color(hex: 0x1D4ED8)
    }

    public var infoSoft: Color {
        isDark ? Color(hex: 0x3B82F6, opacity: 0.18) : Color(hex: 0x2563EB, opacity: 0.11)
    }

    public func applying(fluid: FluidUIConfig) -> DreamPalette {
        let colors = fluid.accent.colors(isDark: isDark)
        return DreamPalette(
            isDark: isDark,
            fluid: fluid,
            paper: paper,
            appBg: appBg,
            appSurface: appSurface,
            appRaised: appRaised,
            appSelected: appSelected,
            line: line,
            lineSubtle: lineSubtle,
            lineStrong: lineStrong,
            wash: wash,
            washStrong: washStrong,
            sidebarActive: sidebarActive,
            rowHover: rowHover,
            rowSelected: rowSelected,
            text: text,
            dim: dim,
            faint: faint,
            accent: fluid.accent == .vermilion ? accent : colors.accent,
            accentSoft: fluid.accent == .vermilion ? accentSoft : colors.soft,
            accentText: fluid.accent == .vermilion ? accentText : colors.text,
            success: success,
            successSoft: successSoft,
            danger: danger,
            dangerSoft: dangerSoft,
            primaryButtonBg: primaryButtonBg,
            primaryButtonFg: primaryButtonFg,
            brandClaude: brandClaude,
            brandTeams: brandTeams,
            brandOutlook: brandOutlook,
            brandOrca: brandOrca,
            brandWhatsApp: brandWhatsApp,
            brandGmail: brandGmail,
            barTrack: barTrack,
            barActive: barActive,
            cardShadow: cardShadow,
            paletteShadow: paletteShadow,
            windowSurfaceNSColor: windowSurfaceNSColor
        )
    }
}

// MARK: - Fluid UI Configuration (Live Hot-Reloadable via `~/.config/copycat/ui.json`)

public enum FluidAccent: String, CaseIterable, Codable, Identifiable, Sendable {
    case vermilion
    case cobalt
    case emerald
    case violet
    case rose
    case graphite

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .vermilion: "Vermilion"
        case .cobalt: "Cobalt"
        case .emerald: "Emerald"
        case .violet: "Violet"
        case .rose: "Rose"
        case .graphite: "Graphite"
        }
    }

    public func colors(isDark: Bool) -> (accent: Color, text: Color, soft: Color) {
        switch self {
        case .vermilion:
            return isDark
                ? (Color(hex: 0xEE6018), Color(hex: 0xF49260), Color(hex: 0xEE6018, opacity: 0.15))
                : (Color(hex: 0xEE6018), Color(hex: 0xB8470F), Color(hex: 0xEE6018, opacity: 0.10))
        case .cobalt:
            return isDark
                ? (Color(hex: 0x3B82F6), Color(hex: 0x93C5FD), Color(hex: 0x3B82F6, opacity: 0.16))
                : (Color(hex: 0x2563EB), Color(hex: 0x1D4ED8), Color(hex: 0x2563EB, opacity: 0.10))
        case .emerald:
            return isDark
                ? (Color(hex: 0x10B981), Color(hex: 0x6EE7B7), Color(hex: 0x10B981, opacity: 0.15))
                : (Color(hex: 0x059669), Color(hex: 0x047857), Color(hex: 0x059669, opacity: 0.10))
        case .violet:
            return isDark
                ? (Color(hex: 0x8B5CF6), Color(hex: 0xC4B5FD), Color(hex: 0x8B5CF6, opacity: 0.16))
                : (Color(hex: 0x7C3AED), Color(hex: 0x6D28D9), Color(hex: 0x7C3AED, opacity: 0.10))
        case .rose:
            return isDark
                ? (Color(hex: 0xF43F5E), Color(hex: 0xFDA4AF), Color(hex: 0xF43F5E, opacity: 0.16))
                : (Color(hex: 0xE11D48), Color(hex: 0xBE123C), Color(hex: 0xE11D48, opacity: 0.10))
        case .graphite:
            return isDark
                ? (Color(hex: 0xA1A1AA), Color(hex: 0xE4E4E7), Color(hex: 0xA1A1AA, opacity: 0.16))
                : (Color(hex: 0x3F3F46), Color(hex: 0x27272A), Color(hex: 0x3F3F46, opacity: 0.10))
        }
    }
}

public enum FluidDensity: String, CaseIterable, Codable, Identifiable, Sendable {
    case compact
    case standard
    case comfortable

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .compact: "Compact"
        case .standard: "Default"
        case .comfortable: "Spacious"
        }
    }

    public var inboxRowHeight: CGFloat {
        switch self {
        case .compact: 36
        case .standard: 43
        case .comfortable: 50
        }
    }
}

public enum FluidFontChoice: String, CaseIterable, Codable, Identifiable, Sendable {
    case geist
    case system
    case mono

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .geist: "Geist"
        case .system: "SF Pro"
        case .mono: "Mono"
        }
    }
}

public enum FluidTextScale: String, CaseIterable, Codable, Identifiable, Sendable {
    case compact
    case standard
    case large

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .compact: "Small"
        case .standard: "Default"
        case .large: "Large"
        }
    }

    public var multiplier: CGFloat {
        switch self {
        case .compact: 0.93
        case .standard: 1.0
        case .large: 1.08
        }
    }
}

public enum FluidCornerStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case sharp
    case standard
    case soft

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .sharp: "Sharp"
        case .standard: "Default"
        case .soft: "Soft"
        }
    }

    public var panelRadius: CGFloat {
        switch self {
        case .sharp: 6
        case .standard: 12
        case .soft: 16
        }
    }
}

public enum FluidSidebarWidth: String, CaseIterable, Codable, Identifiable, Sendable {
    case narrow
    case standard
    case wide

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .narrow: "Narrow"
        case .standard: "Default"
        case .wide: "Wide"
        }
    }

    public var points: CGFloat {
        switch self {
        case .narrow: 184
        case .standard: 204
        case .wide: 232
        }
    }
}

/// Live local UI token config stored at `~/.config/copycat/ui.json`.
/// Editable directly in Settings, via natural-language Fluid UI prompts, or by any local AI coding agent.
public struct FluidUIConfig: Codable, Equatable, Sendable {
    public var accent: FluidAccent
    public var density: FluidDensity
    public var fontFamily: FluidFontChoice
    public var textScale: FluidTextScale
    public var cornerStyle: FluidCornerStyle
    public var sidebarWidth: FluidSidebarWidth
    public var translucentSidebar: Bool

    public static let `default` = FluidUIConfig(
        accent: .vermilion,
        density: .standard,
        fontFamily: .geist,
        textScale: .standard,
        cornerStyle: .standard,
        sidebarWidth: .standard,
        translucentSidebar: true
    )

    public init(
        accent: FluidAccent = .vermilion,
        density: FluidDensity = .standard,
        fontFamily: FluidFontChoice = .geist,
        textScale: FluidTextScale = .standard,
        cornerStyle: FluidCornerStyle = .standard,
        sidebarWidth: FluidSidebarWidth = .standard,
        translucentSidebar: Bool = true
    ) {
        self.accent = accent
        self.density = density
        self.fontFamily = fontFamily
        self.textScale = textScale
        self.cornerStyle = cornerStyle
        self.sidebarWidth = sidebarWidth
        self.translucentSidebar = translucentSidebar
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FluidUIConfig.default
        self.accent = (try? c.decodeIfPresent(FluidAccent.self, forKey: .accent)) ?? d.accent
        self.density = (try? c.decodeIfPresent(FluidDensity.self, forKey: .density)) ?? d.density
        self.fontFamily = (try? c.decodeIfPresent(FluidFontChoice.self, forKey: .fontFamily)) ?? d.fontFamily
        self.textScale = (try? c.decodeIfPresent(FluidTextScale.self, forKey: .textScale)) ?? d.textScale
        self.cornerStyle = (try? c.decodeIfPresent(FluidCornerStyle.self, forKey: .cornerStyle)) ?? d.cornerStyle
        self.sidebarWidth = (try? c.decodeIfPresent(FluidSidebarWidth.self, forKey: .sidebarWidth)) ?? d.sidebarWidth
        self.translucentSidebar = (try? c.decodeIfPresent(Bool.self, forKey: .translucentSidebar)) ?? d.translucentSidebar
    }

    public static var configFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("copycat", isDirectory: true)
            .appendingPathComponent("ui.json")
    }

    public static func loadFromDisk(url: URL = configFileURL) -> FluidUIConfig? {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(FluidUIConfig.self, from: data) else {
            return nil
        }
        return decoded
    }

    public func saveToDisk(url: URL = configFileURL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Deterministic <1ms local parser for plain-English cosmetic UI tweaks (e.g. "compact rows, cobalt accent, sharp corners").
    /// Uses strict word boundaries so normal words like "unread", "microsoft", or "preset" never misfire.
    public func applyingNaturalLanguage(_ rawPrompt: String) -> (config: FluidUIConfig, changes: [String], requestedTheme: ThemeMode?) {
        let lower = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return (self, [], nil) }

        func matches(_ phrase: String) -> Bool {
            let escaped = NSRegularExpression.escapedPattern(for: phrase)
            return lower.range(of: "\\b\(escaped)\\b", options: .regularExpression) != nil
        }

        var next = self
        var changes: [String] = []
        var theme: ThemeMode? = nil

        if matches("reset") || matches("default ui") || matches("restore default") || matches("reset ui") {
            return (.default, ["Reset Fluid UI to defaults"], nil)
        }

        // Theme
        if matches("dark mode") || matches("dark theme") || lower == "dark" {
            theme = .dark
            changes.append("Dark theme")
        } else if matches("light mode") || matches("light theme") || lower == "light" {
            theme = .light
            changes.append("Light theme")
        }

        // Accent color
        if matches("blue") || matches("cobalt") {
            next.accent = .cobalt
            changes.append("Cobalt accent")
        } else if matches("green") || matches("emerald") || matches("mint") {
            next.accent = .emerald
            changes.append("Emerald accent")
        } else if matches("purple") || matches("violet") || matches("indigo") {
            next.accent = .violet
            changes.append("Violet accent")
        } else if matches("pink") || matches("rose") || matches("red") || matches("crimson") {
            next.accent = .rose
            changes.append("Rose accent")
        } else if (matches("mono") && matches("accent")) || matches("graphite") || matches("minimal") || matches("grey") || matches("gray") {
            next.accent = .graphite
            changes.append("Graphite accent")
        } else if matches("orange") || matches("vermilion") {
            next.accent = .vermilion
            changes.append("Vermilion accent")
        }

        // Density
        if matches("compact") || matches("dense") || matches("tighter") || matches("tight rows") {
            next.density = .compact
            changes.append("Compact row density")
        } else if matches("spacious") || matches("comfortable") || matches("roomy") || matches("more padding") {
            next.density = .comfortable
            changes.append("Spacious row density")
        }

        // Font family
        if matches("sf pro") || matches("system font") || matches("apple font") {
            next.fontFamily = .system
            changes.append("SF Pro font")
        } else if matches("monospace") || matches("mono font") || matches("terminal font") {
            next.fontFamily = .mono
            changes.append("Monospace font")
        } else if matches("geist") {
            next.fontFamily = .geist
            changes.append("Geist font")
        }

        // Text scale
        if matches("larger text") || matches("bigger text") || matches("bigger font") || matches("large font") || matches("increase font") {
            next.textScale = .large
            changes.append("Larger text")
        } else if matches("smaller text") || matches("smaller font") || matches("small font") || matches("decrease font") {
            next.textScale = .compact
            changes.append("Smaller text")
        }

        // Corners
        if matches("sharp") || matches("square") || matches("less rounded") {
            next.cornerStyle = .sharp
            changes.append("Sharp corners")
        } else if matches("soft") || matches("rounder") || matches("rounded") || matches("pill") {
            next.cornerStyle = .soft
            changes.append("Soft corners")
        }

        // Sidebar width & vibrancy
        if matches("narrow sidebar") || matches("slimmer sidebar") || matches("smaller sidebar") {
            next.sidebarWidth = .narrow
            changes.append("Narrow sidebar")
        } else if matches("wider sidebar") || matches("wide sidebar") || matches("bigger sidebar") {
            next.sidebarWidth = .wide
            changes.append("Wide sidebar")
        }
        if matches("solid sidebar") || matches("no vibrancy") || matches("opaque sidebar") || matches("disable blur") {
            next.translucentSidebar = false
            changes.append("Solid sidebar")
        } else if matches("translucent") || matches("glass") || matches("vibrancy") {
            next.translucentSidebar = true
            changes.append("Translucent sidebar")
        }

        return (next, changes, theme)
    }
}

public enum DreamFont {
    @MainActor public static var activeChoice: FluidFontChoice = .geist
    @MainActor public static var activeScale: CGFloat = 1.0

    @MainActor
    public static func sans(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let scaled = size * activeScale
        switch activeChoice {
        case .geist:
            return Font.custom("Geist", size: scaled).weight(weight)
        case .system:
            return Font.system(size: scaled, weight: weight, design: .default)
        case .mono:
            return Font.custom("Geist Mono", size: scaled * 0.94).weight(weight)
        }
    }

    @MainActor
    public static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        Font.custom("Geist Mono", size: size * activeScale).weight(weight)
    }
}

public enum DreamMotion {
    /// Emil Kowalski strong exponential ease-out: cubic-bezier(0.23, 1, 0.32, 1)
    public static let smooth = Animation.timingCurve(0.23, 1.0, 0.32, 1.0, duration: 0.18)
    /// Snappy reveal for interactive popovers, pills, and chevrons
    public static let snappy = Animation.timingCurve(0.23, 1.0, 0.32, 1.0, duration: 0.14)
    /// Asymmetric modal entrance (180ms) & faster exit (120ms)
    public static let modalEnter = Animation.timingCurve(0.23, 1.0, 0.32, 1.0, duration: 0.18)
    public static let modalExit = Animation.timingCurve(0.23, 1.0, 0.32, 1.0, duration: 0.12)
    /// Sonner-inspired toast entrance
    public static let toastEnter = Animation.timingCurve(0.23, 1.0, 0.32, 1.0, duration: 0.24)
    /// Micro hover / tactile press release
    public static let micro = Animation.timingCurve(0.23, 1.0, 0.32, 1.0, duration: 0.12)
}

public extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b, opacity: opacity)
    }
}

private struct DreamPaletteKey: EnvironmentKey {
    static let defaultValue: DreamPalette = .light
}

public extension EnvironmentValues {
    var dream: DreamPalette {
        get { self[DreamPaletteKey.self] }
        set { self[DreamPaletteKey.self] = newValue }
    }
}
