import AppKit
import LyriftCore
import SwiftUI

// MARK: - Style Preset Mini Card

struct StylePresetCard: View {
    let preset: LyricsStylePreset
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                colors: [Color(red: 0.86, green: 0.89, blue: 0.94), Color(red: 0.94, green: 0.95, blue: 0.98)],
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
                .frame(height: 46)
                .clipShape(swatchShape)
                .overlay(
                    swatchShape.strokeBorder(
                        isSelected
                            ? Color.accentColor
                            : (isHovered ? Color.primary.opacity(0.26) : Color.primary.opacity(0.12)),
                        lineWidth: isSelected ? 2 : 0.75
                    )
                )
                .overlay(alignment: .topTrailing) {
                    if isSelected {
                        ZStack {
                            Circle()
                                .fill(Color.accentColor)
                            Image(systemName: "checkmark")
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundStyle(.white)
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
                                    colors: [Color.white.opacity(0.35), .clear],
                                    startPoint: .top,
                                    endPoint: .center
                                )
                            )
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isSelected
                                    ? Color.white.opacity(0.85)
                                    : (isHovered ? Color.primary.opacity(0.36) : Color.primary.opacity(0.18)),
                                lineWidth: isSelected ? 1.2 : 0.75
                            )
                    )
                    .shadow(color: .black.opacity(0.14), radius: 2, x: 0, y: 1)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.72))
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
