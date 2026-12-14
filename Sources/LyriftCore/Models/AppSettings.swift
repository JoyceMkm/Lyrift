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
    case lrclibOnly

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return L10n.Models.providerAuto
        case .neteaseFirst: return L10n.Models.providerNetEaseFirst
        case .lrclibOnly: return L10n.Models.providerLRCLIBOnly
        }
    }

    public var providerOrder: [LyricsProviderID] {
        switch self {
        case .auto: return [.lrclib, .netease]
        case .neteaseFirst: return [.netease, .lrclib]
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
    public static let softSecondary = RGBAColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.74)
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

public struct AppSettings: Codable, Equatable, Sendable {
    public static let minFontSize: Double = 14
    public static let maxFontSize: Double = 60
    public static let defaultFontSize: Double = 24
    public static let backdropOpacityRange: ClosedRange<Double> = 0.2...0.95
    public static let defaultBackdropOpacity: Double = 0.72
    public static let overlayWidthRange: ClosedRange<Double> = 420...1400
    public static let defaultOverlayWidth: Double = 780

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
        backdropOpacity: Double = 0.72,
        maxOverlayWidth: Double = 780,
        primaryColor: RGBAColor = .pureWhite,
        secondaryColor: RGBAColor = .softSecondary,
        providerPreference: ProviderPreference = .auto,
        autoCheckUpdates: Bool = true
    ) {
        self.isOverlayVisible = isOverlayVisible
        self.isClickThroughLocked = isClickThroughLocked
        self.hideWhenPaused = hideWhenPaused
        self.showOverFullscreen = showOverFullscreen
        self.displayMode = displayMode
        self.backdropStyle = backdropStyle
        self.textEffect = textEffect
        self.showTranslation = showTranslation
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

    private enum CodingKeys: String, CodingKey {
        case isOverlayVisible
        case isClickThroughLocked
        case hideWhenPaused
        case showOverFullscreen
        case displayMode
        case backdropStyle
        case textEffect
        case showTranslation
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
