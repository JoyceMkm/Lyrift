import AppKit
import LyriftCore
import SwiftUI

// MARK: - Motion Tokens

public enum LyriftMotion {
    public static let snappy: Animation = .spring(response: 0.24, dampingFraction: 0.84)
    public static let gentle: Animation = .spring(response: 0.34, dampingFraction: 0.86)
    public static let micro: Animation = .easeOut(duration: 0.14)
}

// MARK: - Control Tone

public enum LyriftControlTone: Equatable, Sendable {
    /// Adapts automatically to macOS Light and Dark appearance (MenuBar & Settings).
    case adaptive
    /// Designed for dark translucent HUD surfaces (Floating Lyrics overlay).
    case lightOnDark
}

// MARK: - Native AppKit Visual Effect Wrapper

public struct LyriftVisualEffectView: NSViewRepresentable {
    public let material: NSVisualEffectView.Material
    public let blendingMode: NSVisualEffectView.BlendingMode
    public let state: NSVisualEffectView.State
    public let isEmphasized: Bool
    public let allowsWindowDrag: Bool

    public init(
        material: NSVisualEffectView.Material = .hudWindow,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        state: NSVisualEffectView.State = .active,
        isEmphasized: Bool = true,
        allowsWindowDrag: Bool = false
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.state = state
        self.isEmphasized = isEmphasized
        self.allowsWindowDrag = allowsWindowDrag
    }

    public final class ConfigurableVisualEffectView: NSVisualEffectView {
        var allowsWindowDrag: Bool = false
        public override var mouseDownCanMoveWindow: Bool { allowsWindowDrag }
    }

    public func makeNSView(context: Context) -> ConfigurableVisualEffectView {
        let view = ConfigurableVisualEffectView()
        applyProperties(to: view)
        return view
    }

    public func updateNSView(_ nsView: ConfigurableVisualEffectView, context: Context) {
        applyProperties(to: nsView)
    }

    private func applyProperties(to view: ConfigurableVisualEffectView) {
        if view.material != material { view.material = material }
        if view.blendingMode != blendingMode { view.blendingMode = blendingMode }
        if view.state != state { view.state = state }
        if view.isEmphasized != isEmphasized { view.isEmphasized = isEmphasized }
        view.allowsWindowDrag = allowsWindowDrag
    }
}

// MARK: - Optical Frosted Glass Pill Surface

/// Layered Apple Music / Control Center optical glass pill surface shared between
/// `FloatingLyricsView` (`.behindWindow`) and `SettingsView` preview stage (`.withinWindow`).
public struct LyriftGlassPillSurface: View {
    public let opacity: Double
    public let cornerRadius: CGFloat
    public let isInteractive: Bool
    public let blendingMode: NSVisualEffectView.BlendingMode
    public let material: NSVisualEffectView.Material
    public let allowsWindowDrag: Bool

    public init(
        opacity: Double,
        cornerRadius: CGFloat = 18,
        isInteractive: Bool = false,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        material: NSVisualEffectView.Material = .hudWindow,
        allowsWindowDrag: Bool = false
    ) {
        self.opacity = opacity
        self.cornerRadius = cornerRadius
        self.isInteractive = isInteractive
        self.blendingMode = blendingMode
        self.material = material
        self.allowsWindowDrag = allowsWindowDrag
    }

    private var clampedOpacity: Double {
        min(1.0, max(0.0, opacity))
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack {
            if blendingMode == .withinWindow {
                // Inside Settings stage preview, combine native SwiftUI `.ultraThinMaterial`
                // (which authentically refracts sibling SwiftUI wallpaper gradients) with a
                // dark HUD tint so the preview matches the live desktop `.hudWindow` panel.
                LyriftVisualEffectView(
                    material: material,
                    blendingMode: .withinWindow,
                    state: .active,
                    isEmphasized: true,
                    allowsWindowDrag: false
                )
                .opacity(clampedOpacity * 0.25)

                Rectangle()
                    .fill(.ultraThinMaterial)
                    .environment(\.colorScheme, .dark)
                    .opacity(clampedOpacity)
            } else {
                LyriftVisualEffectView(
                    material: material,
                    blendingMode: blendingMode,
                    state: .active,
                    isEmphasized: true,
                    allowsWindowDrag: allowsWindowDrag
                )
                .opacity(clampedOpacity)
            }

            // Subtle optical dark tint gradient (never muddy opaque black).
            LinearGradient(
                colors: [
                    Color.black.opacity(clampedOpacity * 0.14),
                    Color.black.opacity(clampedOpacity * 0.28)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // Whisper-thin top inner sheen across top 38%.
            LinearGradient(
                stops: [
                    .init(color: Color.white.opacity(0.11), location: 0.0),
                    .init(color: Color.white.opacity(0.03), location: 0.20),
                    .init(color: .clear, location: 0.38)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .clipShape(shape)
        .overlay {
            if isInteractive {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.58),
                            Color.accentColor.opacity(0.65)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.25
                )
            } else {
                shape.strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(0.36), location: 0.0),
                            .init(color: Color.white.opacity(0.12), location: 0.48),
                            .init(color: Color.white.opacity(0.06), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
            }
        }
    }
}

// MARK: - Optical Text Effects

public struct LyriftOpticalTextEffect: ViewModifier {
    public let effect: TextEffectStyle
    public let isSecondary: Bool

    public init(effect: TextEffectStyle, isSecondary: Bool = false) {
        self.effect = effect
        self.isSecondary = isSecondary
    }

    public func body(content: Content) -> some View {
        switch effect {
        case .none:
            content
        case .softShadow:
            content
                .shadow(
                    color: Color.black.opacity(isSecondary ? 0.22 : 0.34),
                    radius: 1.0,
                    x: 0,
                    y: 0.8
                )
                .shadow(
                    color: Color.black.opacity(isSecondary ? 0.12 : 0.18),
                    radius: 5.5,
                    x: 0,
                    y: 2.0
                )
        case .crispOutline:
            let d: CGFloat = isSecondary ? 0.7 : 0.9
            let diag: CGFloat = d * 0.7071
            content
                .background {
                    let silhouette = Color.black.mask(content)
                    ZStack {
                        silhouette.offset(x: d, y: 0)
                        silhouette.offset(x: -d, y: 0)
                        silhouette.offset(x: 0, y: d)
                        silhouette.offset(x: 0, y: -d)
                        silhouette.offset(x: diag, y: diag)
                        silhouette.offset(x: -diag, y: diag)
                        silhouette.offset(x: diag, y: -diag)
                        silhouette.offset(x: -diag, y: -diag)
                    }
                    .compositingGroup()
                    .opacity(isSecondary ? 0.64 : 0.78)
                    .shadow(
                        color: Color.black.opacity(isSecondary ? 0.24 : 0.34),
                        radius: isSecondary ? 2.2 : 3.2,
                        x: 0,
                        y: isSecondary ? 1.0 : 1.5
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
        }
    }
}

public extension View {
    func lyriftTextEffect(_ effect: TextEffectStyle, isSecondary: Bool = false) -> some View {
        modifier(LyriftOpticalTextEffect(effect: effect, isSecondary: isSecondary))
    }
}

// MARK: - Translucent Card Surface

public struct LyriftCardSurface: ViewModifier {
    public let cornerRadius: CGFloat
    public let tint: Color?

    public init(cornerRadius: CGFloat = 11, tint: Color? = nil) {
        self.cornerRadius = cornerRadius
        self.tint = tint
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(
                shape.fill(tint.map { $0.opacity(0.09) } ?? Color.primary.opacity(0.045))
            )
            .overlay(
                shape.strokeBorder(
                    tint.map { $0.opacity(0.20) } ?? Color.primary.opacity(0.08),
                    lineWidth: 0.5
                )
            )
    }
}

public extension View {
    func lyriftCardSurface(cornerRadius: CGFloat = 11, tint: Color? = nil) -> some View {
        modifier(LyriftCardSurface(cornerRadius: cornerRadius, tint: tint))
    }
}

// MARK: - System Settings / CleanShot X Style Icon Badge

public struct LyriftIconBadge: View {
    public let systemImage: String
    public let color: Color
    public let size: CGFloat
    public let cornerRadius: CGFloat
    public let symbolSize: CGFloat

    public init(
        systemImage: String,
        color: Color,
        size: CGFloat = 22,
        cornerRadius: CGFloat = 6,
        symbolSize: CGFloat = 11
    ) {
        self.systemImage = systemImage
        self.color = color
        self.size = size
        self.cornerRadius = cornerRadius
        self.symbolSize = symbolSize
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack {
            shape
                .fill(
                    LinearGradient(
                        colors: [color.opacity(0.88), color],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            shape
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.28), .clear],
                        startPoint: .top,
                        endPoint: .center
                    )
                )
            shape
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.36), Color.black.opacity(0.08)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.5
                )

            Image(systemName: systemImage)
                .font(.system(size: symbolSize, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.14), radius: 0.5, x: 0, y: 0.5)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Tactile Button Style

public enum LyriftTactileShape: Equatable, Sendable {
    case capsule
    case circle
    case rounded(CGFloat)
}

public struct LyriftTactileButtonStyle: ButtonStyle {
    public let shape: LyriftTactileShape
    public let tone: LyriftControlTone
    public let pressedScale: CGFloat
    public let horizontalPadding: CGFloat
    public let verticalPadding: CGFloat

    public init(
        shape: LyriftTactileShape = .capsule,
        tone: LyriftControlTone = .adaptive,
        pressedScale: CGFloat = 0.94,
        horizontalPadding: CGFloat = 0,
        verticalPadding: CGFloat = 0
    ) {
        self.shape = shape
        self.tone = tone
        self.pressedScale = pressedScale
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
    }

    public func makeBody(configuration: Configuration) -> some View {
        TactileButtonBody(
            configuration: configuration,
            shape: shape,
            tone: tone,
            pressedScale: pressedScale,
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding
        )
    }

    private struct TactileButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let shape: LyriftTactileShape
        let tone: LyriftControlTone
        let pressedScale: CGFloat
        let horizontalPadding: CGFloat
        let verticalPadding: CGFloat

        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var highlightColor: Color {
            guard isEnabled else { return .clear }
            switch tone {
            case .adaptive:
                if configuration.isPressed { return Color.primary.opacity(0.13) }
                if isHovered { return Color.primary.opacity(0.08) }
                return .clear
            case .lightOnDark:
                if configuration.isPressed { return Color.white.opacity(0.24) }
                if isHovered { return Color.white.opacity(0.15) }
                return .clear
            }
        }

        var body: some View {
            configuration.label
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .background {
                    shapeBackground
                }
                .contentShape(hitShape)
                .opacity(isEnabled ? 1.0 : 0.42)
                .scaleEffect((configuration.isPressed && isEnabled && !reduceMotion) ? pressedScale : 1.0)
                .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: configuration.isPressed)
                .animation(LyriftMotion.micro, value: isHovered)
                .onHover { isHovered = $0 }
        }

        @ViewBuilder
        private var shapeBackground: some View {
            switch shape {
            case .capsule:
                Capsule(style: .continuous).fill(highlightColor)
            case .circle:
                Circle().fill(highlightColor)
            case .rounded(let radius):
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(highlightColor)
            }
        }

        private var hitShape: AnyShape {
            switch shape {
            case .capsule:
                return AnyShape(Capsule(style: .continuous))
            case .circle:
                return AnyShape(Circle())
            case .rounded(let radius):
                return AnyShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            }
        }
    }
}

public extension ButtonStyle where Self == LyriftTactileButtonStyle {
    static func lyriftTactile(
        shape: LyriftTactileShape = .capsule,
        tone: LyriftControlTone = .adaptive,
        pressedScale: CGFloat = 0.94,
        horizontalPadding: CGFloat = 0,
        verticalPadding: CGFloat = 0
    ) -> LyriftTactileButtonStyle {
        LyriftTactileButtonStyle(
            shape: shape,
            tone: tone,
            pressedScale: pressedScale,
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding
        )
    }
}

// MARK: - Unified Capsule Stepper Pill

public struct LyriftStepperPill: View {
    public let valueText: String
    public let tone: LyriftControlTone
    public let minValueWidth: CGFloat
    public let decrementHelp: String
    public let resetHelp: String
    public let incrementHelp: String
    public let isDecrementDisabled: Bool
    public let isIncrementDisabled: Bool
    public let onDecrement: () -> Void
    public let onReset: (() -> Void)?
    public let onIncrement: () -> Void

    public init(
        valueText: String,
        tone: LyriftControlTone = .adaptive,
        minValueWidth: CGFloat = 34,
        decrementHelp: String = "",
        resetHelp: String = "",
        incrementHelp: String = "",
        isDecrementDisabled: Bool = false,
        isIncrementDisabled: Bool = false,
        onDecrement: @escaping () -> Void,
        onReset: (() -> Void)? = nil,
        onIncrement: @escaping () -> Void
    ) {
        self.valueText = valueText
        self.tone = tone
        self.minValueWidth = minValueWidth
        self.decrementHelp = decrementHelp
        self.resetHelp = resetHelp
        self.incrementHelp = incrementHelp
        self.isDecrementDisabled = isDecrementDisabled
        self.isIncrementDisabled = isIncrementDisabled
        self.onDecrement = onDecrement
        self.onReset = onReset
        self.onIncrement = onIncrement
    }

    private var foregroundColor: Color {
        switch tone {
        case .adaptive: return Color.primary
        case .lightOnDark: return Color.white.opacity(0.92)
        }
    }

    private var containerFill: Color {
        switch tone {
        case .adaptive: return Color.primary.opacity(0.055)
        case .lightOnDark: return Color.white.opacity(0.09)
        }
    }

    private var borderColor: Color {
        switch tone {
        case .adaptive: return Color.primary.opacity(0.10)
        case .lightOnDark: return Color.white.opacity(0.16)
        }
    }

    private var dividerColor: Color {
        switch tone {
        case .adaptive: return Color.primary.opacity(0.12)
        case .lightOnDark: return Color.white.opacity(0.18)
        }
    }

    public var body: some View {
        HStack(spacing: 0) {
            Button(action: onDecrement) {
                Image(systemName: "minus")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(foregroundColor)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.lyriftTactile(shape: .capsule, tone: tone, pressedScale: 0.94))
            .disabled(isDecrementDisabled)
            .help(decrementHelp)

            hairlineDivider

            if let onReset {
                Button(action: onReset) {
                    valueLabel
                }
                .buttonStyle(.lyriftTactile(shape: .rounded(4), tone: tone, pressedScale: 0.94))
                .help(resetHelp)
            } else {
                valueLabel
            }

            hairlineDivider

            Button(action: onIncrement) {
                Image(systemName: "plus")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(foregroundColor)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.lyriftTactile(shape: .capsule, tone: tone, pressedScale: 0.94))
            .disabled(isIncrementDisabled)
            .help(incrementHelp)
        }
        .padding(.horizontal, 1)
        .background(Capsule(style: .continuous).fill(containerFill))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(borderColor, lineWidth: 0.5)
        )
        .clipShape(Capsule(style: .continuous))
    }

    private var valueLabel: some View {
        Text(valueText)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(foregroundColor)
            .frame(minWidth: minValueWidth, minHeight: 22)
            .padding(.horizontal, 5)
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(dividerColor)
            .frame(width: 0.5, height: 11)
    }
}

// MARK: - Sliding Capsule Segmented Pill

public struct LyriftSegmentedPill<Selection: Hashable>: View {
    public let options: [Selection]
    @Binding public var selection: Selection
    public let tone: LyriftControlTone
    public let compact: Bool
    public let label: (Selection) -> String
    public let systemImage: ((Selection) -> String?)?

    @Namespace private var pillNamespace
    @State private var hoveredOption: Selection?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        options: [Selection],
        selection: Binding<Selection>,
        tone: LyriftControlTone = .adaptive,
        compact: Bool = false,
        label: @escaping (Selection) -> String,
        systemImage: ((Selection) -> String?)? = nil
    ) {
        self.options = options
        self._selection = selection
        self.tone = tone
        self.compact = compact
        self.label = label
        self.systemImage = systemImage
    }

    private var trackFill: Color {
        switch tone {
        case .adaptive: return Color.primary.opacity(0.06)
        case .lightOnDark: return Color.white.opacity(0.10)
        }
    }

    private var trackBorder: Color {
        switch tone {
        case .adaptive: return Color.primary.opacity(0.08)
        case .lightOnDark: return Color.white.opacity(0.14)
        }
    }

    private func textColor(isSelected: Bool, isHovered: Bool) -> Color {
        switch tone {
        case .adaptive:
            if isSelected { return Color.primary }
            return isHovered ? Color.primary.opacity(0.85) : Color.secondary
        case .lightOnDark:
            if isSelected { return Color.white }
            return isHovered ? Color.white.opacity(0.90) : Color.white.opacity(0.68)
        }
    }

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = selection == option
                let isHovered = hoveredOption == option

                Button {
                    withAnimation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy) {
                        selection = option
                    }
                } label: {
                    HStack(spacing: compact ? 3 : 4) {
                        if let icon = systemImage?(option), !icon.isEmpty {
                            Image(systemName: icon)
                                .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
                        }
                        Text(label(option))
                            .font(.system(size: compact ? 10.5 : 11.5, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(textColor(isSelected: isSelected, isHovered: isHovered))
                    .frame(maxWidth: compact ? nil : .infinity)
                    .padding(.horizontal, compact ? 8 : 10)
                    .padding(.vertical, compact ? 3.5 : 4.5)
                    .background {
                        if isSelected {
                            activeThumb
                                .matchedGeometryEffect(id: "lyriftSegmentedActivePill", in: pillNamespace)
                        } else if isHovered {
                            Capsule(style: .continuous)
                                .fill(tone == .adaptive ? Color.primary.opacity(0.04) : Color.white.opacity(0.08))
                        }
                    }
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredOption = hovering ? option : (hoveredOption == option ? nil : hoveredOption)
                }
            }
        }
        .padding(2)
        .background(Capsule(style: .continuous).fill(trackFill))
        .overlay(Capsule(style: .continuous).strokeBorder(trackBorder, lineWidth: 0.5))
    }

    @ViewBuilder
    private var activeThumb: some View {
        switch tone {
        case .adaptive:
            Capsule(style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                )
                .shadow(color: Color.black.opacity(0.08), radius: 2, x: 0, y: 1)
        case .lightOnDark:
            Capsule(style: .continuous)
                .fill(Color.white.opacity(0.22))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.5)
                )
        }
    }
}

// MARK: - Zero-Idle-CPU Animated Equalizer Bars

/// 3 vertical rounded bars that gently animate ONLY while `isPlaying == true` and Reduce Motion is off.
/// Uses zero timers or CPU wakeups when paused, stopped, or when the enclosing view is dismissed.
public struct AnimatedEqualizerBars: View {
    public let isPlaying: Bool
    public let color: Color
    public let size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        isPlaying: Bool,
        color: Color = .green,
        size: CGFloat = 12
    ) {
        self.isPlaying = isPlaying
        self.color = color
        self.size = size
    }

    public var body: some View {
        if isPlaying && !reduceMotion {
            TimelineView(.periodic(from: .now, by: 0.16)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                let levels = Self.barLevels(at: t)
                barsView(levels: levels, active: true)
                    .animation(.easeInOut(duration: 0.16), value: levels)
            }
        } else if isPlaying {
            barsView(levels: [0.52, 0.94, 0.68], active: true)
        } else {
            barsView(levels: [0.28, 0.28, 0.28], active: false)
        }
    }

    private func barsView(levels: [CGFloat], active: Bool) -> some View {
        let barWidth = max(2, (size * 0.22).rounded(.toNearestOrAwayFromZero))
        let spacing = max(1.5, size * 0.14)

        return HStack(alignment: .bottom, spacing: spacing) {
            ForEach(0..<3, id: \.self) { index in
                Capsule(style: .continuous)
                    .fill(active ? color : color.opacity(0.45))
                    .frame(width: barWidth, height: max(barWidth, size * levels[index]))
            }
        }
        .frame(width: size, height: size, alignment: .bottom)
        .accessibilityHidden(true)
    }

    private static func barLevels(at time: TimeInterval) -> [CGFloat] {
        let b0 = 0.28 + 0.68 * (0.5 + 0.5 * sin(time * 5.2 + 0.0))
        let b1 = 0.28 + 0.72 * (0.5 + 0.5 * sin(time * 6.4 + 1.9))
        let b2 = 0.28 + 0.66 * (0.5 + 0.5 * sin(time * 4.6 + 3.7))
        return [CGFloat(b0), CGFloat(b1), CGFloat(b2)]
    }
}

// MARK: - Playback Progress Micro Bar

/// Thin `2.5pt` rounded progress bar with optional `monospacedDigit` elapsed/total time labels.
/// Mounts a `TimelineView` ONLY while `snapshot.status == .playing` so paused/dismissed states use zero CPU.
public struct PlaybackProgressMicroBar: View {
    public let snapshot: PlaybackSnapshot
    public let showTimeLabels: Bool
    public let barHeight: CGFloat
    public let tint: Color

    public init(
        snapshot: PlaybackSnapshot,
        showTimeLabels: Bool = true,
        barHeight: CGFloat = 2.5,
        tint: Color = .accentColor
    ) {
        self.snapshot = snapshot
        self.showTimeLabels = showTimeLabels
        self.barHeight = barHeight
        self.tint = tint
    }

    private var duration: TimeInterval {
        max(0, snapshot.track?.duration ?? 0)
    }

    public var body: some View {
        if snapshot.status == .playing && duration > 0 {
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                progressContent(position: snapshot.interpolatedPosition(at: context.date))
            }
        } else {
            progressContent(position: snapshot.position)
        }
    }

    private func progressContent(position: TimeInterval) -> some View {
        let clamped = duration > 0 ? min(duration, max(0, position)) : max(0, position)
        let fraction: CGFloat = duration > 0 ? CGFloat(clamped / duration) : 0

        return VStack(spacing: 3) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.11))

                    if fraction > 0, proxy.size.width > 0 {
                        Capsule(style: .continuous)
                            .fill(tint)
                            .frame(width: min(proxy.size.width, max(barHeight, proxy.size.width * fraction)))
                    }
                }
            }
            .frame(height: barHeight)

            if showTimeLabels && duration > 0 {
                HStack {
                    Text(Self.formatTime(clamped))
                        .font(.system(size: 9.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(Self.formatTime(duration))
                        .font(.system(size: 9.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    public static func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}
