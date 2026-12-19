import Foundation
import OSLog

public enum LyricsDisplayMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case dualLine
    case singleLine

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dualLine: return L10n.Models.displayModeDualLine
        case .singleLine: return L10n.Models.displayModeSingleLine
        }
    }
}

public enum BackdropStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case frostedPill
    case shadowTextOnly

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .frostedPill: return L10n.Models.backdropFrostedPill
        case .shadowTextOnly: return L10n.Models.backdropShadowTextOnly
        }
    }
}

public enum TextEffectStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case none
    case softShadow
    case crispOutline

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .none: return L10n.Models.textEffectNone
        case .softShadow: return L10n.Models.textEffectSoftShadow
        case .crispOutline: return L10n.Models.textEffectCrispOutline
        }
    }
}

public enum ProviderPreference: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto
    case neteaseFirst
    case kugouFirst
    case lrclibOnly

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return L10n.Settings.providerAuto
        case .neteaseFirst: return L10n.Models.providerNetEaseFirst
        case .kugouFirst: return L10n.Settings.providerKugouFirst
        case .lrclibOnly: return L10n.Models.providerLRCLIBOnly
        }
    }

    public var providerOrder: [LyricsProviderID] {
        switch self {
        case .auto: return [.lrclib, .netease, .kugou]
        case .neteaseFirst: return [.netease, .kugou, .lrclib]
        case .kugouFirst: return [.kugou, .netease, .lrclib]
        case .lrclibOnly: return [.lrclib]
        }
    }
}

public enum LyricsFontFamily: String, Codable, CaseIterable, Sendable, Identifiable {
    case rounded
    case system
    case pingFang
    case serif
    case monospaced

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .rounded: return L10n.Models.fontRounded
        case .system: return L10n.Models.fontSystem
        case .pingFang: return L10n.Models.fontPingFang
        case .serif: return L10n.Models.fontSerif
        case .monospaced: return L10n.Models.fontMonospaced
        }
    }
}

public enum LyricsFontWeight: String, Codable, CaseIterable, Sendable, Identifiable {
    case regular
    case medium
    case semibold
    case bold

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .regular: return L10n.Models.weightRegular
        case .medium: return L10n.Models.weightMedium
        case .semibold: return L10n.Models.weightSemibold
        case .bold: return L10n.Models.weightBold
        }
    }
}

public struct RGBAColor: Codable, Equatable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = min(1, max(0, red))
        self.green = min(1, max(0, green))
        self.blue = min(1, max(0, blue))
        self.alpha = min(1, max(0, alpha))
    }

    public static let pureWhite = RGBAColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
    public static let softSecondary = RGBAColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.76)

    public func isApproximatelyEqual(to other: RGBAColor, tolerance: Double = 0.01) -> Bool {
        abs(red - other.red) <= tolerance
            && abs(green - other.green) <= tolerance
            && abs(blue - other.blue) <= tolerance
            && abs(alpha - other.alpha) <= tolerance
    }
}

public enum AccentColorPreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case pureWhite
    case warmGold
    case mintGreen
    case skyBlue
    case softPink

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .pureWhite: return L10n.Models.colorPureWhite
        case .warmGold: return L10n.Models.colorWarmGold
        case .mintGreen: return L10n.Models.colorMintGreen
        case .skyBlue: return L10n.Models.colorSkyBlue
        case .softPink: return L10n.Models.colorSoftPink
        }
    }

    public var rgba: RGBAColor {
        switch self {
        case .pureWhite: return RGBAColor(red: 1.0, green: 1.0, blue: 1.0)
        case .warmGold: return RGBAColor(red: 1.0, green: 0.87, blue: 0.56)
        case .mintGreen: return RGBAColor(red: 0.45, green: 0.93, blue: 0.62)
        case .skyBlue: return RGBAColor(red: 0.58, green: 0.85, blue: 1.0)
        case .softPink: return RGBAColor(red: 1.0, green: 0.72, blue: 0.84)
        }
    }
}

public enum LyricsStylePreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case frostedGlass
    case cinemaSubtitle
    case minimalFloat
    case warmVinyl
    case coolMist
    case lightFrosted

    public var id: String { rawValue }

    public var isLightAppearance: Bool {
        self == .lightFrosted
    }

    public var title: String {
        switch self {
        case .frostedGlass: return L10n.Presets.frostedGlassTitle
        case .cinemaSubtitle: return L10n.Presets.cinemaSubtitleTitle
        case .minimalFloat: return L10n.Presets.minimalFloatTitle
        case .warmVinyl: return L10n.Presets.warmVinylTitle
        case .coolMist: return L10n.Presets.coolMistTitle
        case .lightFrosted: return L10n.Presets.lightFrostedTitle
        }
    }

    public var subtitle: String {
        switch self {
        case .frostedGlass: return L10n.Presets.frostedGlassSubtitle
        case .cinemaSubtitle: return L10n.Presets.cinemaSubtitleSubtitle
        case .minimalFloat: return L10n.Presets.minimalFloatSubtitle
        case .warmVinyl: return L10n.Presets.warmVinylSubtitle
        case .coolMist: return L10n.Presets.coolMistSubtitle
        case .lightFrosted: return L10n.Presets.lightFrostedSubtitle
        }
    }

    public var backdropStyle: BackdropStyle {
        switch self {
        case .frostedGlass, .warmVinyl, .coolMist, .lightFrosted:
            return .frostedPill
        case .cinemaSubtitle, .minimalFloat:
            return .shadowTextOnly
        }
    }

    public var textEffect: TextEffectStyle {
        switch self {
        case .cinemaSubtitle:
            return .crispOutline
        case .frostedGlass, .minimalFloat, .warmVinyl, .coolMist:
            return .softShadow
        case .lightFrosted:
            return .none
        }
    }

    public var fontFamily: LyricsFontFamily {
        switch self {
        case .frostedGlass, .coolMist, .lightFrosted:
            return .rounded
        case .cinemaSubtitle:
            return .system
        case .minimalFloat:
            return .pingFang
        case .warmVinyl:
            return .serif
        }
    }

    public var fontWeight: LyricsFontWeight {
        switch self {
        case .frostedGlass, .cinemaSubtitle, .warmVinyl, .lightFrosted:
            return .semibold
        case .minimalFloat, .coolMist:
            return .medium
        }
    }

    public var fontSize: Double {
        switch self {
        case .frostedGlass: return 24
        case .cinemaSubtitle: return 26
        case .minimalFloat: return 23
        case .warmVinyl: return 25
        case .coolMist: return 24
        case .lightFrosted: return 24
        }
    }

    public var backdropOpacity: Double {
        switch self {
        case .frostedGlass: return 0.68
        case .cinemaSubtitle: return 0.68
        case .minimalFloat: return 0.68
        case .warmVinyl: return 0.76
        case .coolMist: return 0.60
        case .lightFrosted: return 0.78
        }
    }

    public var primaryColor: RGBAColor {
        switch self {
        case .frostedGlass, .minimalFloat:
            return .pureWhite
        case .cinemaSubtitle:
            return RGBAColor(red: 0.99, green: 0.98, blue: 0.94, alpha: 1.0)
        case .warmVinyl:
            return RGBAColor(red: 1.0, green: 0.89, blue: 0.62, alpha: 1.0)
        case .coolMist:
            return RGBAColor(red: 0.88, green: 0.95, blue: 1.0, alpha: 1.0)
        case .lightFrosted:
            return RGBAColor(red: 0.11, green: 0.12, blue: 0.15, alpha: 0.96)
        }
    }

    public var secondaryColor: RGBAColor {
        switch self {
        case .frostedGlass:
            return RGBAColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.76)
        case .cinemaSubtitle:
            return RGBAColor(red: 0.99, green: 0.98, blue: 0.94, alpha: 0.78)
        case .minimalFloat:
            return RGBAColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.72)
        case .warmVinyl:
            return RGBAColor(red: 1.0, green: 0.94, blue: 0.80, alpha: 0.74)
        case .coolMist:
            return RGBAColor(red: 0.88, green: 0.95, blue: 1.0, alpha: 0.72)
        case .lightFrosted:
            return RGBAColor(red: 0.11, green: 0.12, blue: 0.15, alpha: 0.72)
        }
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public static let minFontSize: Double = 14
    public static let maxFontSize: Double = 60
    public static let defaultFontSize: Double = 24
    public static let backdropOpacityRange: ClosedRange<Double> = 0.2...0.95
    public static let defaultBackdropOpacity: Double = 0.68
    public static let overlayWidthRange: ClosedRange<Double> = 420...1400
    public static let defaultOverlayWidth: Double = 780
    public static let globalLyricsOffsetRange: ClosedRange<Double> = -5.0...5.0
    public static let defaultGlobalLyricsOffset: Double = 0
    public static let hoverFadeOpacityRange: ClosedRange<Double> = 0.05...0.60
    public static let defaultHoverFadeOpacity: Double = 0.18
    public static let menuBarLyricsMaxWidthRange: ClosedRange<Double> = 120...360
    public static let defaultMenuBarLyricsMaxWidth: Double = 220

    private static func clamp(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        guard !value.isNaN else { return fallback }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    public var isOverlayVisible: Bool
    public var isClickThroughLocked: Bool
    public var hideWhenPaused: Bool
    public var showOverFullscreen: Bool
    public var displayMode: LyricsDisplayMode
    public var backdropStyle: BackdropStyle
    public var textEffect: TextEffectStyle
    public var showTranslation: Bool
    public var showRomanization: Bool
    public var enableKaraokeHighlight: Bool
    public var globalLyricsOffset: Double
    public var fadeOnMouseHover: Bool
    public var hoverFadeOpacity: Double
    public var showInMenuBar: Bool
    public var menuBarLyricsMaxWidth: Double
    public var globalHotkeysEnabled: Bool
    public var hasCompletedOnboarding: Bool
    public var fontFamily: LyricsFontFamily
    public var fontWeight: LyricsFontWeight
    public var fontSize: Double
    public var backdropOpacity: Double
    public var maxOverlayWidth: Double
    public var primaryColor: RGBAColor
    public var secondaryColor: RGBAColor
    public var providerPreference: ProviderPreference
    public var autoCheckUpdates: Bool

    public init(
        isOverlayVisible: Bool = true,
        isClickThroughLocked: Bool = true,
        hideWhenPaused: Bool = false,
        showOverFullscreen: Bool = true,
        displayMode: LyricsDisplayMode = .dualLine,
        backdropStyle: BackdropStyle = .frostedPill,
        textEffect: TextEffectStyle = .softShadow,
        showTranslation: Bool = true,
        fontFamily: LyricsFontFamily = .rounded,
        fontWeight: LyricsFontWeight = .semibold,
        fontSize: Double = AppSettings.defaultFontSize,
        backdropOpacity: Double = AppSettings.defaultBackdropOpacity,
        maxOverlayWidth: Double = AppSettings.defaultOverlayWidth,
        primaryColor: RGBAColor = .pureWhite,
        secondaryColor: RGBAColor = .softSecondary,
        providerPreference: ProviderPreference = .auto,
        autoCheckUpdates: Bool = true,
        showRomanization: Bool = false,
        enableKaraokeHighlight: Bool = true,
        globalLyricsOffset: Double = AppSettings.defaultGlobalLyricsOffset,
        fadeOnMouseHover: Bool = true,
        hoverFadeOpacity: Double = AppSettings.defaultHoverFadeOpacity,
        showInMenuBar: Bool = false,
        menuBarLyricsMaxWidth: Double = AppSettings.defaultMenuBarLyricsMaxWidth,
        globalHotkeysEnabled: Bool = true,
        hasCompletedOnboarding: Bool = false
    ) {
        self.isOverlayVisible = isOverlayVisible
        self.isClickThroughLocked = isClickThroughLocked
        self.hideWhenPaused = hideWhenPaused
        self.showOverFullscreen = showOverFullscreen
        self.displayMode = displayMode
        self.backdropStyle = backdropStyle
        self.textEffect = textEffect
        self.showTranslation = showTranslation
        self.showRomanization = showRomanization
        self.enableKaraokeHighlight = enableKaraokeHighlight
        self.globalLyricsOffset = Self.clamp(globalLyricsOffset, to: Self.globalLyricsOffsetRange, fallback: Self.defaultGlobalLyricsOffset)
        self.fadeOnMouseHover = fadeOnMouseHover
        self.hoverFadeOpacity = Self.clamp(hoverFadeOpacity, to: Self.hoverFadeOpacityRange, fallback: Self.defaultHoverFadeOpacity)
        self.showInMenuBar = showInMenuBar
        self.menuBarLyricsMaxWidth = Self.clamp(menuBarLyricsMaxWidth, to: Self.menuBarLyricsMaxWidthRange, fallback: Self.defaultMenuBarLyricsMaxWidth)
        self.globalHotkeysEnabled = globalHotkeysEnabled
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.fontFamily = fontFamily
        self.fontWeight = fontWeight
        self.fontSize = Self.clamp(fontSize, to: Self.minFontSize...Self.maxFontSize, fallback: Self.defaultFontSize)
        self.backdropOpacity = Self.clamp(backdropOpacity, to: Self.backdropOpacityRange, fallback: Self.defaultBackdropOpacity)
        self.maxOverlayWidth = Self.clamp(maxOverlayWidth, to: Self.overlayWidthRange, fallback: Self.defaultOverlayWidth)
        self.primaryColor = primaryColor
        self.secondaryColor = secondaryColor
        self.providerPreference = providerPreference
        self.autoCheckUpdates = autoCheckUpdates
    }

    public mutating func apply(preset: LyricsStylePreset) {
        backdropStyle = preset.backdropStyle
        textEffect = preset.textEffect
        fontFamily = preset.fontFamily
        fontWeight = preset.fontWeight
        fontSize = Self.clamp(preset.fontSize, to: Self.minFontSize...Self.maxFontSize, fallback: Self.defaultFontSize)
        backdropOpacity = Self.clamp(preset.backdropOpacity, to: Self.backdropOpacityRange, fallback: Self.defaultBackdropOpacity)
        primaryColor = preset.primaryColor
        secondaryColor = preset.secondaryColor
    }

    public var matchingStylePreset: LyricsStylePreset? {
        let tolerance = 0.01
        return LyricsStylePreset.allCases.first { preset in
            backdropStyle == preset.backdropStyle
                && textEffect == preset.textEffect
                && fontFamily == preset.fontFamily
                && fontWeight == preset.fontWeight
                && abs(fontSize - preset.fontSize) <= tolerance
                && abs(backdropOpacity - preset.backdropOpacity) <= tolerance
                && primaryColor.isApproximatelyEqual(to: preset.primaryColor, tolerance: tolerance)
                && secondaryColor.isApproximatelyEqual(to: preset.secondaryColor, tolerance: tolerance)
        }
    }

    public mutating func restoreDefaultAppearance() {
        apply(preset: .frostedGlass)
        displayMode = .dualLine
        showTranslation = true
        showRomanization = false
        enableKaraokeHighlight = true
        maxOverlayWidth = Self.defaultOverlayWidth
    }

    private enum CodingKeys: String, CodingKey {
        case isOverlayVisible
        case isClickThroughLocked
        case hideWhenPaused
        case showOverFullscreen
        case displayMode
        case backdropStyle
        case textEffect
        case showTranslation
        case showRomanization
        case enableKaraokeHighlight
        case globalLyricsOffset
        case fadeOnMouseHover
        case hoverFadeOpacity
        case showInMenuBar
        case menuBarLyricsMaxWidth
        case globalHotkeysEnabled
        case hasCompletedOnboarding
        case fontFamily
        case fontWeight
        case fontSize
        case backdropOpacity
        case maxOverlayWidth
        case primaryColor
        case secondaryColor
        case accentColor // legacy v0.1 key for seamless migration
        case providerPreference
        case autoCheckUpdates
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()

        self.isOverlayVisible = (try? c.decodeIfPresent(Bool.self, forKey: .isOverlayVisible)) ?? defaults.isOverlayVisible
        self.isClickThroughLocked = (try? c.decodeIfPresent(Bool.self, forKey: .isClickThroughLocked)) ?? defaults.isClickThroughLocked
        self.hideWhenPaused = (try? c.decodeIfPresent(Bool.self, forKey: .hideWhenPaused)) ?? defaults.hideWhenPaused
        self.showOverFullscreen = (try? c.decodeIfPresent(Bool.self, forKey: .showOverFullscreen)) ?? defaults.showOverFullscreen
        self.displayMode = (try? c.decodeIfPresent(LyricsDisplayMode.self, forKey: .displayMode)) ?? defaults.displayMode
        self.backdropStyle = (try? c.decodeIfPresent(BackdropStyle.self, forKey: .backdropStyle)) ?? defaults.backdropStyle
        self.textEffect = (try? c.decodeIfPresent(TextEffectStyle.self, forKey: .textEffect)) ?? defaults.textEffect
        self.showTranslation = (try? c.decodeIfPresent(Bool.self, forKey: .showTranslation)) ?? defaults.showTranslation
        self.showRomanization = (try? c.decodeIfPresent(Bool.self, forKey: .showRomanization)) ?? defaults.showRomanization
        self.enableKaraokeHighlight = (try? c.decodeIfPresent(Bool.self, forKey: .enableKaraokeHighlight)) ?? defaults.enableKaraokeHighlight
        let rawGlobalOffset = (try? c.decodeIfPresent(Double.self, forKey: .globalLyricsOffset)) ?? defaults.globalLyricsOffset
        self.globalLyricsOffset = Self.clamp(rawGlobalOffset, to: Self.globalLyricsOffsetRange, fallback: defaults.globalLyricsOffset)
        self.fadeOnMouseHover = (try? c.decodeIfPresent(Bool.self, forKey: .fadeOnMouseHover)) ?? defaults.fadeOnMouseHover
        let rawHoverFadeOpacity = (try? c.decodeIfPresent(Double.self, forKey: .hoverFadeOpacity)) ?? defaults.hoverFadeOpacity
        self.hoverFadeOpacity = Self.clamp(rawHoverFadeOpacity, to: Self.hoverFadeOpacityRange, fallback: defaults.hoverFadeOpacity)
        self.showInMenuBar = (try? c.decodeIfPresent(Bool.self, forKey: .showInMenuBar)) ?? defaults.showInMenuBar
        let rawMenuBarMaxWidth = (try? c.decodeIfPresent(Double.self, forKey: .menuBarLyricsMaxWidth)) ?? defaults.menuBarLyricsMaxWidth
        self.menuBarLyricsMaxWidth = Self.clamp(rawMenuBarMaxWidth, to: Self.menuBarLyricsMaxWidthRange, fallback: defaults.menuBarLyricsMaxWidth)
        self.globalHotkeysEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .globalHotkeysEnabled)) ?? defaults.globalHotkeysEnabled
        self.hasCompletedOnboarding = (try? c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding)) ?? defaults.hasCompletedOnboarding
        self.fontFamily = (try? c.decodeIfPresent(LyricsFontFamily.self, forKey: .fontFamily)) ?? defaults.fontFamily
        self.fontWeight = (try? c.decodeIfPresent(LyricsFontWeight.self, forKey: .fontWeight)) ?? defaults.fontWeight
        let rawFontSize = (try? c.decodeIfPresent(Double.self, forKey: .fontSize)) ?? defaults.fontSize
        self.fontSize = Self.clamp(rawFontSize, to: Self.minFontSize...Self.maxFontSize, fallback: defaults.fontSize)
        let rawBackdropOpacity = (try? c.decodeIfPresent(Double.self, forKey: .backdropOpacity)) ?? defaults.backdropOpacity
        self.backdropOpacity = Self.clamp(rawBackdropOpacity, to: Self.backdropOpacityRange, fallback: defaults.backdropOpacity)
        let rawMaxOverlayWidth = (try? c.decodeIfPresent(Double.self, forKey: .maxOverlayWidth)) ?? defaults.maxOverlayWidth
        self.maxOverlayWidth = Self.clamp(rawMaxOverlayWidth, to: Self.overlayWidthRange, fallback: defaults.maxOverlayWidth)

        if let savedPrimary = try? c.decodeIfPresent(RGBAColor.self, forKey: .primaryColor) {
            self.primaryColor = savedPrimary
        } else if let legacyPreset = try? c.decodeIfPresent(AccentColorPreset.self, forKey: .accentColor) {
            self.primaryColor = legacyPreset.rgba
        } else {
            self.primaryColor = defaults.primaryColor
        }

        self.secondaryColor = (try? c.decodeIfPresent(RGBAColor.self, forKey: .secondaryColor)) ?? defaults.secondaryColor
        self.providerPreference = (try? c.decodeIfPresent(ProviderPreference.self, forKey: .providerPreference)) ?? defaults.providerPreference
        self.autoCheckUpdates = (try? c.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates)) ?? defaults.autoCheckUpdates
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(isOverlayVisible, forKey: .isOverlayVisible)
        try c.encode(isClickThroughLocked, forKey: .isClickThroughLocked)
        try c.encode(hideWhenPaused, forKey: .hideWhenPaused)
        try c.encode(showOverFullscreen, forKey: .showOverFullscreen)
        try c.encode(displayMode, forKey: .displayMode)
        try c.encode(backdropStyle, forKey: .backdropStyle)
        try c.encode(textEffect, forKey: .textEffect)
        try c.encode(showTranslation, forKey: .showTranslation)
        try c.encode(showRomanization, forKey: .showRomanization)
        try c.encode(enableKaraokeHighlight, forKey: .enableKaraokeHighlight)
        try c.encode(globalLyricsOffset, forKey: .globalLyricsOffset)
        try c.encode(fadeOnMouseHover, forKey: .fadeOnMouseHover)
        try c.encode(hoverFadeOpacity, forKey: .hoverFadeOpacity)
        try c.encode(showInMenuBar, forKey: .showInMenuBar)
        try c.encode(menuBarLyricsMaxWidth, forKey: .menuBarLyricsMaxWidth)
        try c.encode(globalHotkeysEnabled, forKey: .globalHotkeysEnabled)
        try c.encode(hasCompletedOnboarding, forKey: .hasCompletedOnboarding)
        try c.encode(fontFamily, forKey: .fontFamily)
        try c.encode(fontWeight, forKey: .fontWeight)
        try c.encode(fontSize, forKey: .fontSize)
        try c.encode(backdropOpacity, forKey: .backdropOpacity)
        try c.encode(maxOverlayWidth, forKey: .maxOverlayWidth)
        try c.encode(primaryColor, forKey: .primaryColor)
        try c.encode(secondaryColor, forKey: .secondaryColor)
        try c.encode(providerPreference, forKey: .providerPreference)
        try c.encode(autoCheckUpdates, forKey: .autoCheckUpdates)
    }

    private static let defaultsKey = "com.lyrift.app.settings.v1"
    private static let logger = Logger(subsystem: "com.lyrift.app", category: "AppSettings")

    public static func load(from defaults: UserDefaults = .standard) -> AppSettings {
        guard let data = defaults.data(forKey: defaultsKey) else {
            return AppSettings()
        }
        do {
            return try JSONDecoder().decode(AppSettings.self, from: data)
        } catch {
            logger.error("Failed to decode persisted AppSettings; falling back to defaults: \(error.localizedDescription, privacy: .public)")
            return AppSettings()
        }
    }

    public func save(to defaults: UserDefaults = .standard) {
        do {
            let data = try JSONEncoder().encode(self)
            defaults.set(data, forKey: Self.defaultsKey)
        } catch {
            Self.logger.error("Failed to encode AppSettings for persistence: \(error.localizedDescription, privacy: .public)")
        }
    }
}
