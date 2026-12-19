import AppKit
import LyriftCore
import QuartzCore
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
    /// Charcoal ink controls designed for bright frosted glass surfaces (`LyricsStylePreset.lightFrosted`).
    case darkOnLight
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

// MARK: - Host Window Visibility Observer

/// Zero-size AppKit observer that tracks whether the enclosing `NSWindow` is actually visible
/// on screen (`window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)`).
///
/// Crucial for `MenuBarExtra(.window)`, which hides by calling `orderOut` without destroying its
/// SwiftUI view hierarchy: gating `TimelineView`s on this visibility eliminates 100% of background
/// animation CPU & timer wakeups while the popover is closed.
public struct LyriftWindowVisibilityObserver: NSViewRepresentable {
    public let onVisibilityChange: @MainActor (Bool) -> Void

    public init(onVisibilityChange: @escaping @MainActor (Bool) -> Void) {
        self.onVisibilityChange = onVisibilityChange
    }

    private final class ObserverTokenBag: @unchecked Sendable {
        private let lock = NSLock()
        private var visibilityObservation: NSKeyValueObservation?
        private var notificationTokens: [NSObjectProtocol] = []

        func replace(
            visibilityObservation: NSKeyValueObservation?,
            notificationTokens: [NSObjectProtocol]
        ) {
            lock.lock()
            let previousObservation = self.visibilityObservation
            let previousTokens = self.notificationTokens
            self.visibilityObservation = visibilityObservation
            self.notificationTokens = notificationTokens
            lock.unlock()

            previousObservation?.invalidate()
            for token in previousTokens {
                NotificationCenter.default.removeObserver(token)
            }
        }

        func invalidateAll() {
            replace(visibilityObservation: nil, notificationTokens: [])
        }

        deinit {
            invalidateAll()
        }
    }

    public final class ObserverView: NSView {
        var onVisibilityChange: (@MainActor (Bool) -> Void)?

        private let tokenBag = ObserverTokenBag()
        private weak var observedWindow: NSWindow?
        private var evaluationTask: Task<Void, Never>?
        private var lastReportedVisibility: Bool?
        private var isPendingClose = false
        private var isTornDown = false

        public override var intrinsicContentSize: NSSize { .zero }

        public override func hitTest(_ point: NSPoint) -> NSView? { nil }

        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncObservedWindowIfNeeded(forceEvaluate: true)
        }

        func syncObservedWindowIfNeeded(forceEvaluate: Bool = false) {
            guard !isTornDown else { return }
            let currentWindow = window
            if currentWindow !== observedWindow {
                attach(to: currentWindow)
                scheduleVisibilityEvaluation()
            } else if forceEvaluate {
                scheduleVisibilityEvaluation()
            }
        }

        func tearDown() {
            isTornDown = true
            evaluationTask?.cancel()
            evaluationTask = nil
            tokenBag.invalidateAll()
            observedWindow = nil
            onVisibilityChange = nil
        }

        deinit {
            tokenBag.invalidateAll()
        }

        private func attach(to newWindow: NSWindow?) {
            tokenBag.invalidateAll()
            observedWindow = newWindow
            isPendingClose = false

            guard let newWindow else { return }

            let kvo = newWindow.observe(\.isVisible, options: [.new]) { [weak self] _, change in
                let isNowVisible = change.newValue == true
                Task { @MainActor [weak self] in
                    guard let self, !self.isTornDown else { return }
                    if isNowVisible {
                        self.isPendingClose = false
                    }
                    self.scheduleVisibilityEvaluation()
                }
            }

            let center = NotificationCenter.default
            let notificationConfigs: [(Notification.Name, Bool, Bool)] = [
                // (name, marksPendingClose, clearsPendingCloseWhenVisible)
                (NSWindow.didChangeOcclusionStateNotification, false, true),
                (NSWindow.didBecomeKeyNotification, false, true),
                (NSWindow.didResignKeyNotification, false, false),
                (NSWindow.willCloseNotification, true, false),
                (NSWindow.didMiniaturizeNotification, false, false),
                (NSWindow.didDeminiaturizeNotification, false, true)
            ]

            let tokens: [NSObjectProtocol] = notificationConfigs.map { name, marksClose, clearsClose in
                center.addObserver(forName: name, object: newWindow, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, !self.isTornDown else { return }
                        if marksClose {
                            self.isPendingClose = true
                        } else if clearsClose,
                                  let win = self.observedWindow,
                                  win.isVisible && !win.isMiniaturized
                        {
                            self.isPendingClose = false
                        }
                        self.scheduleVisibilityEvaluation()
                    }
                }
            }

            tokenBag.replace(visibilityObservation: kvo, notificationTokens: tokens)
        }

        private func scheduleVisibilityEvaluation() {
            guard !isTornDown else { return }
            evaluationTask?.cancel()
            evaluationTask = Task { @MainActor [weak self] in
                guard let self, !Task.isCancelled, !self.isTornDown else { return }
                self.evaluationTask = nil
                let isVisible = self.computeCurrentVisibility()
                if self.lastReportedVisibility != isVisible {
                    self.lastReportedVisibility = isVisible
                    self.onVisibilityChange?(isVisible)
                }
            }
        }

        private func computeCurrentVisibility() -> Bool {
            guard !isPendingClose, let window = observedWindow else { return false }
            return window.isVisible
                && !window.isMiniaturized
                && window.occlusionState.contains(.visible)
        }
    }

    public func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView(frame: .zero)
        view.onVisibilityChange = onVisibilityChange
        return view
    }

    public func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.onVisibilityChange = onVisibilityChange
        nsView.syncObservedWindowIfNeeded()
    }

    public static func dismantleNSView(_ nsView: ObserverView, coordinator: ()) {
        nsView.tearDown()
    }
}

// MARK: - Outer-Only CoreAnimation Elevation Shadow

/// Lightweight AppKit/CoreAnimation outer-only drop shadow using a single `CALayer` with a
/// rounded-rect `shadowPath` masked by an `evenOdd` `CAShapeLayer` interior cutout.
///
/// Rebuilds paths strictly inside `layout()` when geometry changes — avoiding SwiftUI
/// `.compositingGroup()` + `.blendMode(.destinationOut)` offscreen rasterization passes and
/// keeping translucent `.behindWindow` glass surfaces 100% free of interior darkening.
public struct LyriftOuterShadowView: NSViewRepresentable {
    /// Explicit corner radius, or `nil` to render a full pill capsule (`min(w, h) / 2`).
    public let cornerRadius: CGFloat?
    public let color: Color
    public let radius: CGFloat
    public let y: CGFloat
    /// Optional inset when the caller expands this view's frame outward via `.padding(-inset)`
    /// so the entire shadow bleed stays strictly inside `bounds`.
    public let contentInset: CGFloat

    public init(
        cornerRadius: CGFloat? = nil,
        color: Color,
        radius: CGFloat,
        y: CGFloat = 0,
        contentInset: CGFloat = 0
    ) {
        self.cornerRadius = cornerRadius
        self.color = color
        self.radius = radius
        self.y = y
        self.contentInset = contentInset
    }

    public static func recommendedBleed(radius: CGFloat, y: CGFloat) -> CGFloat {
        ceil(radius * 2.5 + abs(y) + 6)
    }

    public final class OuterShadowNSView: NSView {
        private struct LayoutSignature: Equatable {
            let bounds: CGRect
            let cornerRadius: CGFloat?
            let shadowRadius: CGFloat
            let offsetY: CGFloat
            let contentInset: CGFloat
            let backingScale: CGFloat
        }

        private struct StyleSignature: Equatable {
            let red: CGFloat
            let green: CGFloat
            let blue: CGFloat
            let alpha: CGFloat
            let shadowRadius: CGFloat
            let offsetY: CGFloat
        }

        private let shadowLayer = CALayer()
        private let cutoutMaskLayer = CAShapeLayer()

        private var cornerRadius: CGFloat?
        private var color: Color = .clear
        private var shadowRadius: CGFloat = 0
        private var offsetY: CGFloat = 0
        private var contentInset: CGFloat = 0

        private var lastLayoutSignature: LayoutSignature?
        private var lastStyleSignature: StyleSignature?

        public override var isOpaque: Bool { false }

        public override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            configureLayers()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        public override func hitTest(_ point: NSPoint) -> NSView? { nil }

        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            needsLayout = true
        }

        public override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            needsLayout = true
        }

        public override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            applyStyleIfNeeded(force: true)
        }

        func configure(
            cornerRadius: CGFloat?,
            color: Color,
            radius: CGFloat,
            y: CGFloat,
            contentInset: CGFloat
        ) {
            let geometryChanged = self.cornerRadius != cornerRadius
                || self.shadowRadius != radius
                || self.offsetY != y
                || self.contentInset != contentInset

            self.cornerRadius = cornerRadius
            self.color = color
            self.shadowRadius = radius
            self.offsetY = y
            self.contentInset = contentInset

            applyStyleIfNeeded(force: false)
            if geometryChanged {
                needsLayout = true
            }
        }

        public override func layout() {
            super.layout()

            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
            let signature = LayoutSignature(
                bounds: bounds,
                cornerRadius: cornerRadius,
                shadowRadius: shadowRadius,
                offsetY: offsetY,
                contentInset: contentInset,
                backingScale: scale
            )
            guard signature != lastLayoutSignature else { return }
            lastLayoutSignature = signature

            let pillBounds: CGRect
            let shadowFrame: CGRect
            let pillInShadow: CGRect

            if contentInset > 0 {
                pillBounds = bounds.insetBy(dx: contentInset, dy: contentInset)
                shadowFrame = bounds
                pillInShadow = CGRect(
                    x: contentInset,
                    y: contentInset,
                    width: pillBounds.width,
                    height: pillBounds.height
                )
            } else {
                let bleed = LyriftOuterShadowView.recommendedBleed(radius: shadowRadius, y: offsetY)
                pillBounds = bounds
                shadowFrame = bounds.insetBy(dx: -bleed, dy: -bleed)
                pillInShadow = CGRect(x: bleed, y: bleed, width: bounds.width, height: bounds.height)
            }

            CATransaction.begin()
            CATransaction.setDisableActions(true)

            if let hostLayer = layer {
                hostLayer.masksToBounds = false
                hostLayer.contentsScale = scale
                if shadowLayer.superlayer !== hostLayer {
                    hostLayer.addSublayer(shadowLayer)
                }
            }
            shadowLayer.contentsScale = scale
            cutoutMaskLayer.contentsScale = scale

            guard pillBounds.width > 0.5, pillBounds.height > 0.5 else {
                shadowLayer.shadowPath = nil
                cutoutMaskLayer.path = nil
                CATransaction.commit()
                return
            }

            let maxRadius = min(pillInShadow.width, pillInShadow.height) * 0.5
            let resolvedRadius = min(maxRadius, max(0, cornerRadius ?? maxRadius))
            let pillPath = CGPath(
                roundedRect: pillInShadow,
                cornerWidth: resolvedRadius,
                cornerHeight: resolvedRadius,
                transform: nil
            )

            shadowLayer.frame = shadowFrame
            shadowLayer.shadowPath = pillPath

            cutoutMaskLayer.frame = shadowLayer.bounds
            let maskPath = CGMutablePath()
            maskPath.addRect(shadowLayer.bounds)
            maskPath.addPath(pillPath)
            cutoutMaskLayer.path = maskPath

            CATransaction.commit()
        }

        private func configureLayers() {
            wantsLayer = true
            layerContentsRedrawPolicy = .never
            clipsToBounds = false
            layer?.masksToBounds = false
            layer?.backgroundColor = nil

            shadowLayer.masksToBounds = false
            shadowLayer.backgroundColor = nil

            cutoutMaskLayer.fillRule = .evenOdd
            cutoutMaskLayer.fillColor = NSColor.black.cgColor
            shadowLayer.mask = cutoutMaskLayer

            layer?.addSublayer(shadowLayer)
        }

        private func applyStyleIfNeeded(force: Bool) {
            var resolved = NSColor(color)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                resolved = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(color)
            }

            var r: CGFloat = 0
            var g: CGFloat = 0
            var b: CGFloat = 0
            var a: CGFloat = 0
            if let srgb = resolved.usingColorSpace(.sRGB) {
                srgb.getRed(&r, green: &g, blue: &b, alpha: &a)
            } else {
                a = resolved.alphaComponent
            }

            let styleSignature = StyleSignature(
                red: r,
                green: g,
                blue: b,
                alpha: a,
                shadowRadius: shadowRadius,
                offsetY: offsetY
            )
            guard force || styleSignature != lastStyleSignature else { return }
            lastStyleSignature = styleSignature

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shadowLayer.shadowColor = CGColor(red: r, green: g, blue: b, alpha: 1.0)
            shadowLayer.shadowOpacity = Float(max(0, min(1, a)))
            shadowLayer.shadowRadius = shadowRadius
            // Non-flipped macOS CALayer: negative height shifts the shadow downward.
            shadowLayer.shadowOffset = CGSize(width: 0, height: -offsetY)
            CATransaction.commit()
        }
    }

    public func makeNSView(context: Context) -> OuterShadowNSView {
        let view = OuterShadowNSView(frame: .zero)
        view.configure(
            cornerRadius: cornerRadius,
            color: color,
            radius: radius,
            y: y,
            contentInset: contentInset
        )
        return view
    }

    public func updateNSView(_ nsView: OuterShadowNSView, context: Context) {
        nsView.configure(
            cornerRadius: cornerRadius,
            color: color,
            radius: radius,
            y: y,
            contentInset: contentInset
        )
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
    public let isLightAppearance: Bool

    public init(
        opacity: Double,
        cornerRadius: CGFloat = 18,
        isInteractive: Bool = false,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        material: NSVisualEffectView.Material = .hudWindow,
        allowsWindowDrag: Bool = false,
        isLightAppearance: Bool = false
    ) {
        self.opacity = opacity
        self.cornerRadius = cornerRadius
        self.isInteractive = isInteractive
        self.blendingMode = blendingMode
        self.material = material
        self.allowsWindowDrag = allowsWindowDrag
        self.isLightAppearance = isLightAppearance
    }

    private var clampedOpacity: Double {
        min(1.0, max(0.0, opacity))
    }

    private var resolvedMaterial: NSVisualEffectView.Material {
        if isLightAppearance && material == .hudWindow {
            return .popover
        }
        return material
    }

    /// Smoothly attenuates glass sheen and rim stroke opacity when `opacity < 0.35` so
    /// near-transparent pills never leave a harsh bright outline.
    internal static func rimAttenuation(for opacity: Double) -> Double {
        let clamped = min(1.0, max(0.0, opacity))
        guard clamped < 0.35 else { return 1.0 }
        return clamped / 0.35
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let rimScale = Self.rimAttenuation(for: clampedOpacity)

        ZStack {
            if blendingMode == .withinWindow {
                // Inside Settings stage preview, combine native SwiftUI `.ultraThinMaterial`
                // (which authentically refracts sibling SwiftUI wallpaper gradients) with a
                // matching light or dark tint so the preview mirrors the live desktop panel.
                LyriftVisualEffectView(
                    material: resolvedMaterial,
                    blendingMode: .withinWindow,
                    state: .active,
                    isEmphasized: true,
                    allowsWindowDrag: false
                )
                .environment(\.colorScheme, isLightAppearance ? .light : .dark)
                .opacity(clampedOpacity * 0.25)

                Rectangle()
                    .fill(.ultraThinMaterial)
                    .environment(\.colorScheme, isLightAppearance ? .light : .dark)
                    .opacity(clampedOpacity)
            } else {
                LyriftVisualEffectView(
                    material: resolvedMaterial,
                    blendingMode: blendingMode,
                    state: .active,
                    isEmphasized: true,
                    allowsWindowDrag: allowsWindowDrag
                )
                .environment(\.colorScheme, isLightAppearance ? .light : .dark)
                .opacity(clampedOpacity)
            }

            if isLightAppearance {
                // Soft bright frosted white wash behind charcoal ink lyrics.
                LinearGradient(
                    colors: [
                        Color.white.opacity(clampedOpacity * 0.62),
                        Color.white.opacity(clampedOpacity * 0.48)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // Specular top sheen, smoothly attenuated at low opacity.
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.42 * rimScale), location: 0.0),
                        .init(color: Color.white.opacity(0.14 * rimScale), location: 0.22),
                        .init(color: .clear, location: 0.42)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                // Subtle optical dark tint gradient (never muddy opaque black).
                LinearGradient(
                    colors: [
                        Color.black.opacity(clampedOpacity * 0.14),
                        Color.black.opacity(clampedOpacity * 0.28)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // Whisper-thin top inner sheen across top 38%, attenuated at low opacity.
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.11 * rimScale), location: 0.0),
                        .init(color: Color.white.opacity(0.03 * rimScale), location: 0.20),
                        .init(color: .clear, location: 0.38)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .clipShape(shape)
        .overlay {
            if isInteractive {
                shape.strokeBorder(
                    LinearGradient(
                        colors: isLightAppearance
                            ? [
                                Color.black.opacity(0.24),
                                Color.accentColor.opacity(0.72)
                            ]
                            : [
                                Color.white.opacity(0.58),
                                Color.accentColor.opacity(0.65)
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.25
                )
            } else if isLightAppearance {
                shape.strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(0.68 * rimScale), location: 0.0),
                            .init(color: Color.black.opacity(0.08 * rimScale), location: 0.55),
                            .init(color: Color.black.opacity(0.14 * rimScale), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
            } else {
                shape.strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(0.36 * rimScale), location: 0.0),
                            .init(color: Color.white.opacity(0.12 * rimScale), location: 0.48),
                            .init(color: Color.white.opacity(0.06 * rimScale), location: 1.0)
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
            let d: CGFloat = isSecondary ? 0.65 : 0.85
            content
                .background {
                    let silhouette = Color.black.mask(content)
                    ZStack {
                        silhouette.offset(x: d, y: d)
                        silhouette.offset(x: -d, y: d)
                        silhouette.offset(x: d, y: -d)
                        silhouette.offset(x: -d, y: -d)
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
            case .darkOnLight:
                if configuration.isPressed { return Color.black.opacity(0.16) }
                if isHovered { return Color.black.opacity(0.09) }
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
    public let isEnabled: Bool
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
        isEnabled: Bool = true,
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
        self.isEnabled = isEnabled
        self.isDecrementDisabled = isDecrementDisabled
        self.isIncrementDisabled = isIncrementDisabled
        self.onDecrement = onDecrement
        self.onReset = onReset
        self.onIncrement = onIncrement
    }

    private var canDecrement: Bool {
        isEnabled && !isDecrementDisabled
    }

    private var canIncrement: Bool {
        isEnabled && !isIncrementDisabled
    }

    private var isResetDisabled: Bool {
        !isEnabled || (!canDecrement && !canIncrement)
    }

    private var foregroundColor: Color {
        switch tone {
        case .adaptive: return Color.primary
        case .lightOnDark: return Color.white.opacity(0.92)
        case .darkOnLight: return Color(red: 0.11, green: 0.12, blue: 0.15, opacity: 0.92)
        }
    }

    private var containerFill: Color {
        switch tone {
        case .adaptive: return Color.primary.opacity(0.055)
        case .lightOnDark: return Color.white.opacity(0.09)
        case .darkOnLight: return Color.black.opacity(0.065)
        }
    }

    private var borderColor: Color {
        switch tone {
        case .adaptive: return Color.primary.opacity(0.10)
        case .lightOnDark: return Color.white.opacity(0.16)
        case .darkOnLight: return Color.black.opacity(0.14)
        }
    }

    private var dividerColor: Color {
        switch tone {
        case .adaptive: return Color.primary.opacity(0.12)
        case .lightOnDark: return Color.white.opacity(0.18)
        case .darkOnLight: return Color.black.opacity(0.16)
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
            .disabled(!canDecrement)
            .help(decrementHelp)
            .accessibilityLabel(decrementHelp)

            hairlineDivider

            if let onReset {
                Button(action: onReset) {
                    valueLabel
                }
                .buttonStyle(.lyriftTactile(shape: .rounded(4), tone: tone, pressedScale: 0.94))
                .disabled(isResetDisabled)
                .help(resetHelp)
                .accessibilityLabel(resetHelp)
                .accessibilityValue(valueText)
            } else {
                valueLabel
                    .opacity(isResetDisabled ? 0.42 : 1.0)
            }

            hairlineDivider

            Button(action: onIncrement) {
                Image(systemName: "plus")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(foregroundColor)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.lyriftTactile(shape: .capsule, tone: tone, pressedScale: 0.94))
            .disabled(!canIncrement)
            .help(incrementHelp)
            .accessibilityLabel(incrementHelp)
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

    @Namespace private var pillNamespace
    @State private var hoveredOption: Selection?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        options: [Selection],
        selection: Binding<Selection>,
        tone: LyriftControlTone = .adaptive,
        compact: Bool = false,
        label: @escaping (Selection) -> String
    ) {
        self.options = options
        self._selection = selection
        self.tone = tone
        self.compact = compact
        self.label = label
    }

    private var trackFill: Color {
        switch tone {
        case .adaptive: return Color.primary.opacity(0.06)
        case .lightOnDark: return Color.white.opacity(0.10)
        case .darkOnLight: return Color.black.opacity(0.07)
        }
    }

    private var trackBorder: Color {
        switch tone {
        case .adaptive: return Color.primary.opacity(0.08)
        case .lightOnDark: return Color.white.opacity(0.14)
        case .darkOnLight: return Color.black.opacity(0.12)
        }
    }

    private var hoverFill: Color {
        switch tone {
        case .adaptive: return Color.primary.opacity(0.04)
        case .lightOnDark: return Color.white.opacity(0.08)
        case .darkOnLight: return Color.black.opacity(0.06)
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
        case .darkOnLight:
            if isSelected { return Color(red: 0.11, green: 0.12, blue: 0.15, opacity: 0.96) }
            return isHovered
                ? Color(red: 0.11, green: 0.12, blue: 0.15, opacity: 0.84)
                : Color(red: 0.11, green: 0.12, blue: 0.15, opacity: 0.62)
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
                    Text(label(option))
                        .font(.system(size: compact ? 10.5 : 11.5, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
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
                                    .fill(hoverFill)
                            }
                        }
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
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
        case .darkOnLight:
            Capsule(style: .continuous)
                .fill(Color.white.opacity(0.84))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5)
                )
                .shadow(color: Color.black.opacity(0.08), radius: 2, x: 0, y: 1)
        }
    }
}

// MARK: - Zero-Idle-CPU Animated Equalizer Bars

/// 3 vertical rounded bars that gently animate ONLY while `isPlaying == true`, `isActive == true`,
/// and Reduce Motion is off. Uses zero timers or CPU wakeups when paused, stopped, or hidden.
public struct AnimatedEqualizerBars: View {
    public let isPlaying: Bool
    public let isActive: Bool
    public let color: Color
    public let size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        isPlaying: Bool,
        color: Color = .green,
        size: CGFloat = 12,
        isActive: Bool = true
    ) {
        self.isPlaying = isPlaying
        self.isActive = isActive
        self.color = color
        self.size = size
    }

    public var body: some View {
        if isPlaying && isActive && !reduceMotion {
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                let levels = Self.barLevels(at: t)
                barsView(levels: levels, active: true)
                    .animation(.easeInOut(duration: 0.25), value: levels)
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
/// Mounts a `TimelineView` ONLY while `snapshot.status == .playing && isActive && duration > 0`
/// so paused, stopped, and hidden states use zero CPU and zero wakeups.
public struct PlaybackProgressMicroBar: View {
    public let snapshot: PlaybackSnapshot
    public let isActive: Bool
    public let showTimeLabels: Bool
    public let barHeight: CGFloat
    public let tint: Color

    public init(
        snapshot: PlaybackSnapshot,
        showTimeLabels: Bool = true,
        barHeight: CGFloat = 2.5,
        tint: Color = .accentColor,
        isActive: Bool = true
    ) {
        self.snapshot = snapshot
        self.isActive = isActive
        self.showTimeLabels = showTimeLabels
        self.barHeight = barHeight
        self.tint = tint
    }

    private var duration: TimeInterval {
        max(0, snapshot.track?.duration ?? 0)
    }

    public var body: some View {
        if snapshot.status == .playing && isActive && duration > 0 {
            // `capturedAt` is on the monotonic PlaybackClock timeline, not the wall clock `context.date` uses.
            TimelineView(.periodic(from: .now, by: 1.0)) { _ in
                progressContent(position: snapshot.interpolatedPosition(at: PlaybackClock.now()))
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabelText())
        .accessibilityValue(Self.accessibilityValueText(position: clamped, duration: duration))
    }

    public static func accessibilityLabelText() -> String {
        L10n.text(en: "Playback progress", zhHans: "播放进度")
    }

    public static func accessibilityValueText(position: TimeInterval, duration: TimeInterval) -> String {
        let clamped = duration > 0 ? min(duration, max(0, position)) : max(0, position)
        let elapsedText = formatTime(clamped)
        guard duration > 0 else { return elapsedText }
        let totalText = formatTime(duration)
        return L10n.text(
            en: "\(elapsedText) of \(totalText)",
            zhHans: "\(elapsedText) / \(totalText)"
        )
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
