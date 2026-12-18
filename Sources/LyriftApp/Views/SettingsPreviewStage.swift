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

    var body: some View {
        VStack(spacing: 3.5) {
            Text(previewPrimaryLine)
                .font(.lyriftFont(
                    family: model.settings.fontFamily,
                    size: CGFloat(min(32, model.settings.fontSize)),
                    weight: model.settings.fontWeight
                ))
                .foregroundStyle(Color(rgba: model.settings.primaryColor))
                .lineLimit(1)
                .minimumScaleFactor(0.68)
                .lyriftTextEffect(model.settings.textEffect, isSecondary: false)

            if let secondary = previewSecondaryLine, !secondary.isEmpty {
                Text(secondary)
                    .font(.lyriftFont(
                        family: model.settings.fontFamily,
                        size: CGFloat(min(18, max(11.5, model.settings.fontSize * 0.62))),
                        weight: .medium
                    ))
                    .foregroundStyle(Color(rgba: model.settings.secondaryColor))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .lyriftTextEffect(model.settings.textEffect, isSecondary: true)
            }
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

    private var previewSecondaryLine: String? {
        SettingsView.resolvedPreviewSecondaryLine(
            settings: model.settings,
            currentFrame: model.currentFrame
        )
    }
}
