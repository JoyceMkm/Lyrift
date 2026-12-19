import AppKit
import LyriftCore
import SwiftUI

// MARK: - Luminance Helper

extension RGBAColor {
    /// Rec. 709 relative luminance in `[0, 1]`, shared across Settings swatches, preset cards,
    /// and the live preview glass surface so contrast decisions match the floating overlay.
    var relativeLuminance: Double {
        0.2126 * red + 0.7152 * green + 0.0722 * blue
    }
}

// MARK: - Style Preset Mini Card

struct StylePresetCard: View {
    let preset: LyricsStylePreset
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isLightGlassCard: Bool {
        preset.backdropStyle == .frostedPill && preset.primaryColor.relativeLuminance < 0.42
    }

    private var isBrightCardSurface: Bool {
        preset.isLightAppearance || isLightGlassCard
    }

    private var accentCheckmarkInk: Color {
        guard let srgb = NSColor.controlAccentColor.usingColorSpace(.sRGB) else {
            return .white
        }
        let lum = 0.2126 * Double(srgb.redComponent)
            + 0.7152 * Double(srgb.greenComponent)
            + 0.0722 * Double(srgb.blueComponent)
        return lum >= 0.62 ? Color(red: 0.11, green: 0.12, blue: 0.15, opacity: 0.90) : .white
    }

    private var previewGradient: LinearGradient {
        switch preset {
        case .frostedGlass:
            return LinearGradient(
                colors: [Color(red: 0.16, green: 0.20, blue: 0.34), Color(red: 0.26, green: 0.22, blue: 0.38)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .cinemaSubtitle:
            return LinearGradient(
                colors: [Color(red: 0.12, green: 0.14, blue: 0.19), Color(red: 0.24, green: 0.22, blue: 0.20)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .minimalFloat:
            return LinearGradient(
                colors: [Color(red: 0.18, green: 0.26, blue: 0.36), Color(red: 0.28, green: 0.35, blue: 0.45)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .warmVinyl:
            return LinearGradient(
                colors: [Color(red: 0.22, green: 0.14, blue: 0.11), Color(red: 0.34, green: 0.20, blue: 0.13)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .coolMist:
            return LinearGradient(
                colors: [Color(red: 0.12, green: 0.24, blue: 0.35), Color(red: 0.20, green: 0.34, blue: 0.46)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .lightFrosted:
            return LinearGradient(
                colors: [Color(red: 0.78, green: 0.85, blue: 0.95), Color(red: 0.90, green: 0.88, blue: 0.96)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    var body: some View {
        let swatchShape = RoundedRectangle(cornerRadius: 9, style: .continuous)

        Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    previewGradient

                    VStack(spacing: 2.5) {
                        Text("Aa")
                            .font(.lyriftFont(
                                family: preset.fontFamily,
                                size: 15,
                                weight: preset.fontWeight
                            ))
                            .foregroundStyle(Color(rgba: preset.primaryColor))
                            .lyriftTextEffect(preset.textEffect, isSecondary: false)

                        Capsule(style: .continuous)
                            .fill(Color(rgba: preset.secondaryColor))
                            .frame(width: 24, height: 2.5)
                    }
                    .padding(.horizontal, preset.backdropStyle == .frostedPill ? 10 : 4)
                    .padding(.vertical, preset.backdropStyle == .frostedPill ? 5 : 2)
                    .background {
                        if preset.backdropStyle == .frostedPill {
                            let miniPill = RoundedRectangle(cornerRadius: 7, style: .continuous)
                            if isLightGlassCard {
                                ZStack {
                                    miniPill.fill(Color.white.opacity(min(0.92, preset.backdropOpacity * 0.94)))
                                    miniPill.fill(
                                        LinearGradient(
                                            colors: [Color.white.opacity(0.55), .clear],
                                            startPoint: .top,
                                            endPoint: .center
                                        )
                                    )
                                }
                                .overlay(
                                    miniPill.strokeBorder(Color.black.opacity(0.16), lineWidth: 0.65)
                                )
                                .shadow(color: .black.opacity(0.10), radius: 2.5, x: 0, y: 1)
                            } else {
                                ZStack {
                                    miniPill.fill(Color.black.opacity(preset.backdropOpacity * 0.56))
                                    miniPill.fill(
                                        LinearGradient(
                                            colors: [Color.white.opacity(0.16), .clear],
                                            startPoint: .top,
                                            endPoint: .center
                                        )
                                    )
                                }
                                .overlay(
                                    miniPill.strokeBorder(Color.white.opacity(0.28), lineWidth: 0.6)
                                )
                            }
                        }
                    }
                }
                .frame(height: 46)
                .clipShape(swatchShape)
                .overlay(
                    swatchShape.strokeBorder(
                        isSelected
                            ? Color.accentColor
                            : (isBrightCardSurface
                                ? Color.black.opacity(isHovered ? 0.30 : 0.16)
                                : (isHovered ? Color.primary.opacity(0.26) : Color.primary.opacity(0.14))),
                        lineWidth: isSelected ? 2 : 0.75
                    )
                )
                .overlay(alignment: .topTrailing) {
                    if isSelected {
                        ZStack {
                            Circle()
                                .fill(Color.accentColor)
                            Circle()
                                .strokeBorder(
                                    isBrightCardSurface ? Color.black.opacity(0.16) : Color.white.opacity(0.28),
                                    lineWidth: 0.6
                                )
                            Image(systemName: "checkmark")
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundStyle(accentCheckmarkInk)
                        }
                        .frame(width: 14, height: 14)
                        .shadow(color: .black.opacity(0.22), radius: 2, x: 0, y: 1)
                        .padding(4)
                        .transition(.scale.combined(with: .opacity))
                    }
                }

                Text(preset.title)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.lyriftTactile(shape: .rounded(10), tone: .adaptive, pressedScale: 0.96))
        .onHover { hovering in
            withAnimation(LyriftMotion.micro) {
                isHovered = hovering
            }
        }
        .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: isSelected)
        .help(preset.subtitle)
        .accessibilityLabel(preset.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Circular Color Swatch Button

struct ColorSwatchButton: View {
    let preset: AccentColorPreset
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isBrightSwatch: Bool {
        preset.rgba.relativeLuminance >= 0.55
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                if isSelected {
                    Circle()
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .frame(width: 24, height: 24)
                }

                Circle()
                    .fill(Color(rgba: preset.rgba))
                    .frame(width: 20, height: 20)
                    .overlay(
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(isBrightSwatch ? 0.22 : 0.35), .clear],
                                    startPoint: .top,
                                    endPoint: .center
                                )
                            )
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isSelected
                                    ? (isBrightSwatch ? Color.black.opacity(0.26) : Color.white.opacity(0.85))
                                    : (isBrightSwatch
                                        ? Color.black.opacity(isHovered ? 0.36 : 0.20)
                                        : Color.white.opacity(isHovered ? 0.42 : 0.22)),
                                lineWidth: isSelected ? 1.2 : 0.75
                            )
                    )
                    .shadow(color: .black.opacity(0.14), radius: 2, x: 0, y: 1)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(
                            isBrightSwatch
                                ? Color(red: 0.11, green: 0.12, blue: 0.15, opacity: 0.84)
                                : Color.white.opacity(0.95)
                        )
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: 24, height: 24)
            .scaleEffect(isHovered && !isSelected && !reduceMotion ? 1.07 : 1.0)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(LyriftMotion.micro) {
                isHovered = hovering
            }
        }
        .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: isSelected)
        .help(preset.title)
        .accessibilityLabel(preset.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Physical macOS Keycap Badge

struct KeycapBadge: View {
    let text: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5.5, style: .continuous)

        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(.primary.opacity(0.82))
            .padding(.horizontal, 6.5)
            .frame(minWidth: 22, minHeight: 21)
            .background {
                ZStack {
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                    shape.fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.16), Color.black.opacity(0.04)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            }
            .overlay(
                shape.strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.75)
            )
            .shadow(color: .black.opacity(0.15), radius: 0.6, x: 0, y: 1)
    }
}
