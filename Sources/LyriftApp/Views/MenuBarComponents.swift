import SwiftUI

// MARK: - Popover Visibility Environment

private struct MenuBarPopoverVisibilityKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Propagates `MenuBarView.isPopoverVisible` down to hover-tracking button styles so
    /// `MenuBarExtra` `orderOut` never leaves stale hover highlights stuck on reopen.
    var isMenuBarPopoverVisible: Bool {
        get { self[MenuBarPopoverVisibilityKey.self] }
        set { self[MenuBarPopoverVisibilityKey.self] = newValue }
    }
}

// MARK: - Control Center Quick Tile

enum ControlCenterTileTone: Equatable {
    case accent(Color)
    case subtleTint(Color)
    case neutral
}

struct ControlCenterTile: View {
    let systemImage: String
    let title: String
    let subtitle: String
    let tone: ControlCenterTileTone
    let helpText: String
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                iconBadge

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(titleColor)
                        .lineLimit(1)

                    Text(subtitle)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(subtitleColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(ControlCenterTileButtonStyle(tone: tone))
        .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: tone)
        .help(helpText)
        .accessibilityLabel(title)
        .accessibilityValue(subtitle)
    }

    private var iconBadge: some View {
        ZStack {
            Circle()
                .fill(iconCircleGradient)

            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(isIconFilled ? 0.26 : 0.10), .clear],
                        startPoint: .top,
                        endPoint: .center
                    )
                )

            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(iconForeground)
                .shadow(color: isIconFilled ? Color.black.opacity(0.14) : .clear, radius: 0.5, x: 0, y: 0.5)
        }
        .frame(width: 26, height: 26)
        .accessibilityHidden(true)
    }

    private var isIconFilled: Bool {
        switch tone {
        case .accent, .subtleTint:
            return true
        case .neutral:
            return false
        }
    }

    private var iconCircleGradient: LinearGradient {
        switch tone {
        case .accent(let color):
            return LinearGradient(
                colors: [color.opacity(0.90), color],
                startPoint: .top,
                endPoint: .bottom
            )
        case .subtleTint(let color):
            let baseOpacity = colorScheme == .dark ? 0.72 : 0.78
            return LinearGradient(
                colors: [color.opacity(baseOpacity), color.opacity(baseOpacity + 0.10)],
                startPoint: .top,
                endPoint: .bottom
            )
        case .neutral:
            let fill = Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08)
            return LinearGradient(colors: [fill, fill], startPoint: .top, endPoint: .bottom)
        }
    }

    private var iconForeground: Color {
        switch tone {
        case .accent, .subtleTint:
            return .white
        case .neutral:
            return .secondary
        }
    }

    private var titleColor: Color {
        switch tone {
        case .accent, .subtleTint:
            return .primary
        case .neutral:
            return Color.primary.opacity(0.84)
        }
    }

    private var subtitleColor: Color {
        switch tone {
        case .accent(let color):
            return color
        case .subtleTint, .neutral:
            return .secondary
        }
    }
}

private struct ControlCenterTileButtonStyle: ButtonStyle {
    let tone: ControlCenterTileTone

    func makeBody(configuration: Configuration) -> some View {
        TileBody(configuration: configuration, tone: tone)
    }

    private struct TileBody: View {
        let configuration: ButtonStyleConfiguration
        let tone: ControlCenterTileTone

        @State private var isHovered = false
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isMenuBarPopoverVisible) private var isPopoverVisible

        private let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)

        var body: some View {
            configuration.label
                .background(shape.fill(backgroundColor))
                .overlay(shape.strokeBorder(borderColor, lineWidth: 0.5))
                .contentShape(shape)
                .scaleEffect((configuration.isPressed && !reduceMotion) ? 0.965 : 1.0)
                .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: configuration.isPressed)
                .animation(LyriftMotion.micro, value: isHovered)
                .onHover { isHovered = isPopoverVisible && $0 }
                .onChange(of: isPopoverVisible) { _, visible in
                    if !visible && isHovered {
                        isHovered = false
                    }
                }
                .onDisappear {
                    if isHovered {
                        isHovered = false
                    }
                }
        }

        private var backgroundColor: Color {
            let dark = colorScheme == .dark
            switch tone {
            case .accent(let color):
                if configuration.isPressed { return color.opacity(dark ? 0.28 : 0.20) }
                if isHovered { return color.opacity(dark ? 0.22 : 0.16) }
                return color.opacity(dark ? 0.16 : 0.11)
            case .subtleTint(let color):
                if configuration.isPressed { return color.opacity(dark ? 0.20 : 0.14) }
                if isHovered { return color.opacity(dark ? 0.15 : 0.105) }
                return color.opacity(dark ? 0.105 : 0.075)
            case .neutral:
                if configuration.isPressed { return Color.primary.opacity(dark ? 0.13 : 0.10) }
                if isHovered { return Color.primary.opacity(dark ? 0.095 : 0.075) }
                return Color.primary.opacity(dark ? 0.055 : 0.045)
            }
        }

        private var borderColor: Color {
            let dark = colorScheme == .dark
            switch tone {
            case .accent(let color):
                return color.opacity(isHovered ? (dark ? 0.48 : 0.38) : (dark ? 0.34 : 0.26))
            case .subtleTint(let color):
                return color.opacity(isHovered ? (dark ? 0.34 : 0.26) : (dark ? 0.22 : 0.17))
            case .neutral:
                return Color.primary.opacity(isHovered ? 0.15 : 0.08)
            }
        }
    }
}

// MARK: - Tactile Capsule Pill Button Style

struct MenuBarPillButtonStyle: ButtonStyle {
    let tint: Color?
    let isEmphasized: Bool
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    let pressedScale: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        PillBody(
            configuration: configuration,
            tint: tint,
            isEmphasized: isEmphasized,
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding,
            pressedScale: pressedScale
        )
    }

    private struct PillBody: View {
        let configuration: ButtonStyleConfiguration
        let tint: Color?
        let isEmphasized: Bool
        let horizontalPadding: CGFloat
        let verticalPadding: CGFloat
        let pressedScale: CGFloat

        @State private var isHovered = false
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isMenuBarPopoverVisible) private var isPopoverVisible

        private let shape = Capsule(style: .continuous)

        /// Hover and press feedback only for buttons that can actually be used.
        private var isHighlighted: Bool { isEnabled && isHovered }
        private var isPressed: Bool { isEnabled && configuration.isPressed }

        var body: some View {
            configuration.label
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .background(shape.fill(fillColor))
                .overlay(shape.strokeBorder(strokeColor, lineWidth: 0.5))
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.45)
                .scaleEffect((isPressed && !reduceMotion) ? pressedScale : 1.0)
                .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: configuration.isPressed)
                .animation(LyriftMotion.micro, value: isHovered)
                .onHover { isHovered = isPopoverVisible && isEnabled && $0 }
                .onChange(of: isPopoverVisible) { _, visible in
                    if !visible && isHovered {
                        isHovered = false
                    }
                }
                .onChange(of: isEnabled) { _, enabled in
                    if !enabled && isHovered {
                        isHovered = false
                    }
                }
                .onDisappear {
                    if isHovered {
                        isHovered = false
                    }
                }
        }

        private var fillColor: Color {
            let dark = colorScheme == .dark
            if let tint, isEmphasized {
                if isPressed { return tint.opacity(dark ? 0.32 : 0.24) }
                if isHighlighted { return tint.opacity(dark ? 0.26 : 0.19) }
                return tint.opacity(dark ? 0.20 : 0.14)
            }
            if isPressed { return Color.primary.opacity(0.13) }
            if isHighlighted { return Color.primary.opacity(0.09) }
            return Color.primary.opacity(0.055)
        }

        private var strokeColor: Color {
            let dark = colorScheme == .dark
            if let tint, isEmphasized {
                return tint.opacity(isHighlighted ? (dark ? 0.52 : 0.44) : (dark ? 0.38 : 0.32))
            }
            return Color.primary.opacity(isHighlighted ? 0.17 : 0.09)
        }
    }
}
