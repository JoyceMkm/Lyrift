import LyriftCore
import SwiftUI

// MARK: - Preview Stage Wallpaper

enum PreviewWallpaper: String, CaseIterable, Identifiable {
    case dark
    case light
    case aurora
    case studio

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dark: return L10n.Settings.wallpaperDark
        case .light: return L10n.Settings.wallpaperLight
        case .aurora: return L10n.Settings.wallpaperAurora
        case .studio: return L10n.Settings.wallpaperStudio
        }
    }
}

extension SettingsView {
    @ViewBuilder
    func previewWallpaperBackdrop(_ wallpaper: PreviewWallpaper) -> some View {
        switch wallpaper {
        case .dark:
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.10, green: 0.12, blue: 0.19),
                        Color(red: 0.14, green: 0.13, blue: 0.22),
                        Color(red: 0.09, green: 0.14, blue: 0.20)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color(red: 0.34, green: 0.44, blue: 0.88).opacity(0.32), .clear],
                    center: .topLeading,
                    startRadius: 8,
                    endRadius: 210
                )
                RadialGradient(
                    colors: [Color(red: 0.68, green: 0.32, blue: 0.62).opacity(0.24), .clear],
                    center: .bottomTrailing,
                    startRadius: 6,
                    endRadius: 190
                )
            }

        case .light:
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.86, green: 0.91, blue: 0.98),
                        Color(red: 0.95, green: 0.94, blue: 0.96),
                        Color(red: 0.91, green: 0.95, blue: 0.99)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color(red: 1.0, green: 0.90, blue: 0.78).opacity(0.55), .clear],
                    center: .topTrailing,
                    startRadius: 10,
                    endRadius: 210
                )
                RadialGradient(
                    colors: [Color(red: 0.62, green: 0.78, blue: 0.98).opacity(0.40), .clear],
                    center: .bottomLeading,
                    startRadius: 10,
                    endRadius: 200
                )
            }

        case .aurora:
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.14, green: 0.11, blue: 0.34),
                        Color(red: 0.25, green: 0.16, blue: 0.48),
                        Color(red: 0.12, green: 0.28, blue: 0.42)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color(red: 0.96, green: 0.36, blue: 0.62).opacity(0.55), .clear],
                    center: UnitPoint(x: 0.22, y: 0.32),
                    startRadius: 8,
                    endRadius: 185
                )
                RadialGradient(
                    colors: [Color(red: 0.20, green: 0.82, blue: 0.78).opacity(0.48), .clear],
                    center: UnitPoint(x: 0.80, y: 0.74),
                    startRadius: 8,
                    endRadius: 185
                )
                RadialGradient(
                    colors: [Color(red: 1.0, green: 0.68, blue: 0.32).opacity(0.32), .clear],
                    center: UnitPoint(x: 0.74, y: 0.18),
                    startRadius: 6,
                    endRadius: 140
                )
            }

        case .studio:
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.04, green: 0.045, blue: 0.06),
                        Color(red: 0.075, green: 0.08, blue: 0.10)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                RadialGradient(
                    colors: [Color.white.opacity(0.06), .clear],
                    center: .top,
                    startRadius: 4,
                    endRadius: 190
                )
            }
        }
    }
}

// MARK: - Live Preview Lyrics

/// Live lyric text for the appearance preview. It lives in its own view so that a lyric line change
/// re-renders only this text, not the whole appearance tab with its form controls.
struct SettingsPreviewLyrics: View {
    let model: AppModel

    private static let minPreviewFontSize: CGFloat = 14
    private static let maxPreviewFontSize: CGFloat = 44

    /// Smooth, strictly monotonic mapping across the entire `14...60 pt` range so changes above `32 pt`
    /// remain clearly visible inside the preferences stage without vertical clipping.
    static func previewPrimaryFontSize(for fontSize: Double) -> CGFloat {
        let minSize = AppSettings.minFontSize
        let maxSize = AppSettings.maxFontSize
        let clamped = min(maxSize, max(minSize, fontSize))
        let fraction = (clamped - minSize) / max(1, maxSize - minSize)
        return minPreviewFontSize + (maxPreviewFontSize - minPreviewFontSize) * CGFloat(pow(fraction, 0.78))
    }

    static func previewSecondaryFontSize(for fontSize: Double) -> CGFloat {
        max(11.5, previewPrimaryFontSize(for: fontSize) * 0.62)
    }

    static func previewRomanizationFontSize(for fontSize: Double) -> CGFloat {
        max(10.0, previewPrimaryFontSize(for: fontSize) * 0.48)
    }

    /// Maps `AppSettings.overlayWidthRange` (`420...1400 pt`) proportionally into the preview stage
    /// so adjusting Max Width visibly wraps or widens the preview pill.
    static func previewPillMaxWidth(for maxOverlayWidth: Double, stageInnerWidth: CGFloat = 456) -> CGFloat {
        let range = AppSettings.overlayWidthRange
        let clamped = min(range.upperBound, max(range.lowerBound, maxOverlayWidth))
        let fraction = (clamped - range.lowerBound) / max(1, range.upperBound - range.lowerBound)
        let minPreviewWidth = min(stageInnerWidth, 236)
        return minPreviewWidth + (stageInnerWidth - minPreviewWidth) * CGFloat(fraction)
    }

    private var primaryFontSize: CGFloat {
        Self.previewPrimaryFontSize(for: model.settings.fontSize)
    }

    private var secondaryFontSize: CGFloat {
        Self.previewSecondaryFontSize(for: model.settings.fontSize)
    }

    private var romanizationFontSize: CGFloat {
        Self.previewRomanizationFontSize(for: model.settings.fontSize)
    }

    private var primaryTracking: CGFloat {
        model.settings.fontFamily == .monospaced ? 0 : 0.15
    }

    private var secondaryTracking: CGFloat {
        model.settings.fontFamily == .monospaced ? 0 : 0.1
    }

    private var hasLiveLyric: Bool {
        model.currentFrame.currentLine.map {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } ?? false
    }

    private var previewKaraokeProgress: Double {
        if hasLiveLyric, model.currentFrame.lineProgress > 0.02 {
            return min(0.86, max(0.24, model.currentFrame.lineProgress))
        }
        return 0.62
    }

    var body: some View {
        VStack(spacing: 3.5) {
            VStack(spacing: 1.5) {
                if let romaji = previewRomanizationLine, !romaji.isEmpty {
                    Text(romaji)
                        .font(.lyriftFont(
                            family: model.settings.fontFamily,
                            size: romanizationFontSize,
                            weight: .medium
                        ))
                        .tracking(secondaryTracking)
                        .foregroundStyle(Color(rgba: model.settings.secondaryColor).opacity(0.88))
                        .multilineTextAlignment(.center)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .lyriftTextEffect(model.settings.textEffect, isSecondary: true)
                }

                primaryLyricView
            }

            if let secondary = previewSecondaryLine, !secondary.isEmpty {
                Text(secondary)
                    .font(.lyriftFont(
                        family: model.settings.fontFamily,
                        size: secondaryFontSize,
                        weight: .medium
                    ))
                    .tracking(secondaryTracking)
                    .foregroundStyle(Color(rgba: model.settings.secondaryColor))
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .lyriftTextEffect(model.settings.textEffect, isSecondary: true)
            }
        }
    }

    @ViewBuilder
    private var primaryLyricView: some View {
        let baseText = Text(previewPrimaryLine)
            .font(.lyriftFont(
                family: model.settings.fontFamily,
                size: primaryFontSize,
                weight: model.settings.fontWeight
            ))
            .tracking(primaryTracking)
            .lineSpacing(2)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.65)

        if model.settings.enableKaraokeHighlight {
            let sweep = previewKaraokeProgress
            let feather = 0.06
            let solidEnd = max(0, min(1, sweep - feather * 0.5))
            let fadeEnd = max(solidEnd, min(1, sweep + feather * 0.5))

            baseText
                .foregroundStyle(Color(rgba: model.settings.primaryColor).opacity(0.46))
                .lyriftTextEffect(model.settings.textEffect, isSecondary: false)
                .overlay {
                    baseText
                        .foregroundStyle(Color(rgba: model.settings.primaryColor))
                        .mask {
                            LinearGradient(
                                stops: [
                                    .init(color: .white, location: 0),
                                    .init(color: .white, location: solidEnd),
                                    .init(color: .clear, location: fadeEnd),
                                    .init(color: .clear, location: 1)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        }
                        .allowsHitTesting(false)
                }
        } else {
            baseText
                .foregroundStyle(Color(rgba: model.settings.primaryColor))
                .lyriftTextEffect(model.settings.textEffect, isSecondary: false)
        }
    }

    private var previewPrimaryLine: String {
        if let line = model.currentFrame.currentLine?.text,
           !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return line
        }
        return L10n.Settings.previewSamplePrimary
    }

    private var previewRomanizationLine: String? {
        SettingsView.resolvedPreviewRomanizationLine(
            settings: model.settings,
            currentFrame: model.currentFrame
        )
    }

    private var previewSecondaryLine: String? {
        SettingsView.resolvedPreviewSecondaryLine(
            settings: model.settings,
            currentFrame: model.currentFrame
        )
    }
}
