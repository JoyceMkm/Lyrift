import AppKit
import LyriftCore
import SwiftUI

/// Transparent AppKit overlay placed over the lyrics surface in interactive mode so users can
/// drag directly from any lyric text character with first-click support and hand cursor feedback.
struct WindowDragOverlay: NSViewRepresentable {
    let onDoubleClick: () -> Void

    final class DragView: NSView {
        var onDoubleClick: (() -> Void)?
        private var hoverTrackingArea: NSTrackingArea?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = hoverTrackingArea {
                removeTrackingArea(existing)
            }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            hoverTrackingArea = area
        }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .openHand)
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                onDoubleClick?()
                return
            }
            NSCursor.closedHand.push()
            window?.performDrag(with: event)
            NSCursor.pop()
        }
    }

    func makeNSView(context: Context) -> DragView {
        let view = DragView()
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: DragView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
        nsView.window?.invalidateCursorRects(for: nsView)
    }
}

extension Font {
    static func lyriftFont(
        family: LyricsFontFamily,
        size: CGFloat,
        weight: LyricsFontWeight
    ) -> Font {
        let swiftUIWeight: Font.Weight
        switch weight {
        case .regular: swiftUIWeight = .regular
        case .medium: swiftUIWeight = .medium
        case .semibold: swiftUIWeight = .semibold
        case .bold: swiftUIWeight = .bold
        }

        switch family {
        case .rounded:
            return .system(size: size, weight: swiftUIWeight, design: .rounded)
        case .system:
            return .system(size: size, weight: swiftUIWeight, design: .default)
        case .serif:
            return .system(size: size, weight: swiftUIWeight, design: .serif)
        case .monospaced:
            return .system(size: size, weight: swiftUIWeight, design: .monospaced)
        case .pingFang:
            let psName: String
            switch weight {
            case .regular: psName = "PingFangSC-Regular"
            case .medium: psName = "PingFangSC-Medium"
            case .semibold, .bold: psName = "PingFangSC-Semibold"
            }
            return .custom(psName, size: size)
        }
    }
}

extension Color {
    init(rgba: RGBAColor) {
        self.init(.sRGB, red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha)
    }

    func toRGBAColor(fallback: RGBAColor) -> RGBAColor {
        let nsColor = NSColor(self).usingColorSpace(.sRGB)
        guard let nsColor else { return fallback }
        return RGBAColor(
            red: Double(nsColor.redComponent),
            green: Double(nsColor.greenComponent),
            blue: Double(nsColor.blueComponent),
            alpha: Double(nsColor.alphaComponent)
        )
    }
}

extension View {
    func lyricsTextEffect(_ effect: TextEffectStyle, isSecondary: Bool = false) -> some View {
        lyriftTextEffect(effect, isSecondary: isSecondary)
    }
}

/// Casts an outer-only floating elevation shadow behind a translucent `.behindWindow` glass surface
/// without darkening its interior or wrapping `NSVisualEffectView` in a `.compositingGroup()`.
private struct FloatingSurfaceShadow<S: Shape>: View {
    let shape: S
    let color: Color
    let radius: CGFloat
    let y: CGFloat

    private var bleed: CGFloat {
        ceil(radius * 2.2 + abs(y) + 4)
    }

    var body: some View {
        ZStack {
            shape
                .fill(Color.black)
                .shadow(color: color, radius: radius, x: 0, y: y)

            shape
                .fill(Color.black)
                .blendMode(.destinationOut)
        }
        .padding(bleed)
        .compositingGroup()
        .padding(-bleed)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Apple-style depth glide modifier for cinema-grade lyric line transitions.
private struct LyricDepthGlideModifier: ViewModifier {
    let opacity: Double
    let offsetY: CGFloat
    let scale: CGFloat
    let blurRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .offset(y: offsetY)
            .blur(radius: blurRadius)
            .opacity(opacity)
    }
}

struct FloatingLyricsView: View {
    private static let panelCoordinateSpace = "lyriftPanelSpace"
    private static let pillCornerRadius: CGFloat = 18

    /// Outer padding shared with `FloatingLyricsPanelController` so soft elevation drop shadows
    /// (`radius: 14, y: 5` on the pill and `radius: 10, y: 4` on the control capsule) never clip.
    static let panelHorizontalPadding: CGFloat = 24
    static let panelTopPadding: CGFloat = 12
    static let panelBottomPadding: CGFloat = 22
    static let controlBarAllowance: CGFloat = 42

    let model: AppModel
    var onPillFrameChange: ((CGRect) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: AppModel, onPillFrameChange: ((CGRect) -> Void)? = nil) {
        self.model = model
        self.onPillFrameChange = onPillFrameChange
    }

    private var primaryColor: Color {
        Color(rgba: model.settings.primaryColor)
    }

    private var secondaryColor: Color {
        Color(rgba: model.settings.secondaryColor)
    }

    private var isLyricsFailed: Bool {
        if case .failed = model.lyricsState { return true }
        return false
    }

    private var isPausedDimmed: Bool {
        model.snapshot.status == .paused && !model.isInteractiveMode && !model.isSettingsWindowOpen
    }

    private var primaryTracking: CGFloat {
        model.settings.fontFamily == .monospaced ? 0 : 0.15
    }

    private var secondaryTracking: CGFloat {
        model.settings.fontFamily == .monospaced ? 0 : 0.1
    }

    private var primaryText: String {
        if model.snapshot.track == nil {
            return L10n.Overlay.waitingForSpotify
        }

        switch model.lyricsState {
        case .idle:
            return model.snapshot.track?.displayTitle ?? "Lyrift"
        case .loading:
            return "♪ \(model.snapshot.track?.name ?? "")"
        case .notFound, .failed:
            return "♪ \(model.snapshot.track?.displayTitle ?? "")"
        case .notApplicable:
            if let track = model.snapshot.track {
                return track.name.isEmpty ? track.displayTitle : track.name
            }
            return "Lyrift"
        case .loaded(let doc, _):
            switch doc.kind {
            case .instrumental:
                return L10n.Overlay.instrumentalTitle
            case .plain:
                return "♪ \(model.snapshot.track?.displayTitle ?? "")"
            case .synced:
                if let current = model.currentFrame.currentLine {
                    let trimmed = current.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? "· · ·" : trimmed
                }
                return "♪ \(model.snapshot.track?.name ?? "")"
            }
        }
    }

    private var secondaryText: String? {
        if model.snapshot.track == nil {
            return model.isInteractiveMode ? L10n.Overlay.dragToMoveHint : nil
        }

        if case .failed = model.lyricsState {
            return L10n.Overlay.lyricsFetchFailedHint
        }

        if case .notApplicable = model.lyricsState {
            return model.settings.displayMode == .dualLine ? nonMusicSubtitle(for: model.snapshot.track) : nil
        }

        if model.settings.displayMode == .singleLine {
            if model.settings.showTranslation,
               let translation = model.currentFrame.currentLine?.translation
            {
                return translation
            }
            return nil
        }

        switch model.lyricsState {
        case .loading:
            return L10n.Overlay.searchingLyrics
        case .notFound:
            return L10n.Overlay.noSyncedLyrics
        case .failed:
            return L10n.Overlay.lyricsFetchFailedHint
        case .notApplicable:
            return nonMusicSubtitle(for: model.snapshot.track)
        case .loaded(let doc, _):
            switch doc.kind {
            case .instrumental:
                return model.snapshot.track?.displayTitle
            case .plain:
                return L10n.Overlay.plainLyricsNotice
            case .synced:
                if model.settings.showTranslation,
                   let translation = model.currentFrame.currentLine?.translation
                {
                    return translation
                }
                if let next = model.currentFrame.nextLine?.text, !next.isEmpty {
                    return next
                }
                if model.currentFrame.currentLine == nil {
                    return model.snapshot.track?.artist
                }
                return nil
            }
        case .idle:
            return nil
        }
    }

    private var lineIndexToken: String {
        model.currentFrame.currentIndex.map(String.init) ?? "none"
    }

    private var primaryTransitionID: String {
        "primary-\(lineIndexToken)-\(primaryText)"
    }

    private var secondaryTransitionID: String {
        "secondary-\(lineIndexToken)-\(secondaryText ?? "")"
    }

    private var primaryLineTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .modifier(
                active: LyricDepthGlideModifier(opacity: 0, offsetY: 6, scale: 0.98, blurRadius: 1.5),
                identity: LyricDepthGlideModifier(opacity: 1, offsetY: 0, scale: 1.0, blurRadius: 0)
            ),
            removal: .modifier(
                active: LyricDepthGlideModifier(opacity: 0, offsetY: -5, scale: 0.985, blurRadius: 1.2),
                identity: LyricDepthGlideModifier(opacity: 1, offsetY: 0, scale: 1.0, blurRadius: 0)
            )
        )
    }

    private var secondaryLineTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .modifier(
                active: LyricDepthGlideModifier(opacity: 0, offsetY: 3, scale: 0.99, blurRadius: 0.6),
                identity: LyricDepthGlideModifier(opacity: 1, offsetY: 0, scale: 1.0, blurRadius: 0)
            ),
            removal: .opacity
        )
    }

    private var controlBarTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .opacity
            .combined(with: .scale(scale: 0.96, anchor: .bottom))
            .combined(with: .offset(y: 4))
    }

    var body: some View {
        VStack(spacing: 8) {
            if model.isInteractiveMode {
                interactiveControlBar
                    .transition(controlBarTransition)
            }

            lyricsPill
        }
        // Always fill the fixed NSPanel symmetrically so font/width/line changes stay dead-centered.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.horizontal, Self.panelHorizontalPadding)
        .padding(.top, Self.panelTopPadding)
        .padding(.bottom, Self.panelBottomPadding)
        .coordinateSpace(name: Self.panelCoordinateSpace)
        .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: model.isInteractiveMode)
    }

    private var lyricsPill: some View {
        let pillShape = RoundedRectangle(cornerRadius: Self.pillCornerRadius, style: .continuous)
        let isFrosted = model.settings.backdropStyle == .frostedPill

        return lyricsContent
            .padding(.horizontal, isFrosted ? 24 : 18)
            .padding(.top, isFrosted ? 13 : 11)
            .padding(.bottom, isFrosted ? 11 : 9)
            .frame(maxWidth: CGFloat(model.settings.maxOverlayWidth))
            .background {
                backdropLayer
            }
            .background {
                GeometryReader { proxy in
                    let frame = proxy.frame(in: .named(Self.panelCoordinateSpace)).integral
                    Color.clear
                        .onAppear { onPillFrameChange?(frame) }
                        .onChange(of: frame) { _, newValue in
                            onPillFrameChange?(newValue)
                        }
                }
            }
            .overlay(alignment: .top) {
                if model.isInteractiveMode {
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.42))
                        .frame(width: 28, height: 3.5)
                        .padding(.top, 4.5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
            }
            .overlay {
                if model.isInteractiveMode {
                    WindowDragOverlay {
                        model.openSettingsWindow()
                    }
                    .clipShape(pillShape)
                    .transaction { $0.animation = nil }
                }
            }
    }

    @ViewBuilder
    private var lyricsContent: some View {
        let lyricAnimation = reduceMotion ? LyriftMotion.micro : LyriftMotion.gentle

        VStack(spacing: 5) {
            Text(primaryText)
                .id(primaryTransitionID)
                .font(.lyriftFont(
                    family: model.settings.fontFamily,
                    size: CGFloat(model.settings.fontSize),
                    weight: model.settings.fontWeight
                ))
                .tracking(primaryTracking)
                .lineSpacing(2)
                .foregroundStyle(primaryColor)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .lyriftTextEffect(model.settings.textEffect, isSecondary: false)
                .transition(primaryLineTransition)

            if let secondary = secondaryText, !secondary.isEmpty {
                Text(secondary)
                    .id(secondaryTransitionID)
                    .font(.lyriftFont(
                        family: model.settings.fontFamily,
                        size: CGFloat(max(12, model.settings.fontSize * 0.62)),
                        weight: .medium
                    ))
                    .tracking(secondaryTracking)
                    .foregroundStyle(isLyricsFailed ? Color.orange.opacity(0.92) : secondaryColor)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .lyriftTextEffect(model.settings.textEffect, isSecondary: true)
                    .transition(secondaryLineTransition)
            }
        }
        // Scope lyric-line animations strictly to the text container so glass materials
        // and WindowDragOverlay are never needlessly animated on line transitions.
        .animation(lyricAnimation, value: primaryTransitionID)
        .animation(lyricAnimation, value: secondaryTransitionID)
        .opacity(isPausedDimmed ? 0.64 : 1.0)
        .scaleEffect(isPausedDimmed && !reduceMotion ? 0.992 : 1.0)
        .animation(lyricAnimation, value: isPausedDimmed)
    }

    @ViewBuilder
    private var backdropLayer: some View {
        let pillShape = RoundedRectangle(cornerRadius: Self.pillCornerRadius, style: .continuous)

        switch model.settings.backdropStyle {
        case .frostedPill:
            ZStack {
                FloatingSurfaceShadow(
                    shape: pillShape,
                    color: Color.black.opacity(0.28),
                    radius: 14,
                    y: 5
                )

                LyriftGlassPillSurface(
                    opacity: model.settings.backdropOpacity,
                    cornerRadius: Self.pillCornerRadius,
                    isInteractive: model.isInteractiveMode,
                    blendingMode: .behindWindow,
                    material: .hudWindow,
                    allowsWindowDrag: model.isInteractiveMode
                )
            }
        case .shadowTextOnly:
            if model.isInteractiveMode {
                ZStack {
                    LyriftVisualEffectView(
                        material: .hudWindow,
                        blendingMode: .behindWindow,
                        state: .active,
                        isEmphasized: true,
                        allowsWindowDrag: true
                    )
                    .opacity(0.36)

                    Color.black.opacity(0.14)
                }
                .clipShape(pillShape)
                .overlay {
                    pillShape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.46),
                                Color.accentColor.opacity(0.54)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.0
                    )
                }
                .transition(.opacity)
            } else {
                Color.clear
            }
        }
    }

    private var interactiveControlBar: some View {
        let isPlaying = model.snapshot.status == .playing
        let isUnlocked = !model.settings.isClickThroughLocked
        let canAdjustOffset = model.snapshot.track?.isMusicTrack == true

        return HStack(spacing: 6) {
            // Playback cluster
            HStack(spacing: 2) {
                Button {
                    model.previousTrack()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.90))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.lyriftTactile(shape: .circle, tone: .lightOnDark, pressedScale: 0.94))
                .help(L10n.Overlay.previousTrackHelp)
                .accessibilityLabel(L10n.Overlay.previousTrackHelp)

                Button {
                    model.playPause()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .offset(x: isPlaying ? 0 : 0.75)
                        .frame(width: 26, height: 26)
                        .background(
                            Circle()
                                .fill(Color.white.opacity(0.16))
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
                                )
                        )
                }
                .buttonStyle(.lyriftTactile(shape: .circle, tone: .lightOnDark, pressedScale: 0.94))
                .help(isPlaying ? L10n.Overlay.pauseHelp : L10n.Overlay.playHelp)
                .accessibilityLabel(isPlaying ? L10n.Overlay.pauseHelp : L10n.Overlay.playHelp)

                Button {
                    model.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.90))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.lyriftTactile(shape: .circle, tone: .lightOnDark, pressedScale: 0.94))
                .help(L10n.Overlay.nextTrackHelp)
                .accessibilityLabel(L10n.Overlay.nextTrackHelp)
            }

            if isLyricsFailed {
                barDivider

                Button {
                    model.reloadCurrentLyrics()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.orange.opacity(0.95))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.lyriftTactile(shape: .circle, tone: .lightOnDark, pressedScale: 0.94))
                .help(L10n.Overlay.retryLyricsHelp)
                .accessibilityLabel(L10n.Overlay.retryLyricsHelp)
            }

            barDivider

            // Font size stepper pill (center click resets to default)
            LyriftStepperPill(
                valueText: "\(Int(model.settings.fontSize))",
                tone: .lightOnDark,
                minValueWidth: 26,
                decrementHelp: L10n.Overlay.decreaseFontSizeHelp,
                resetHelp: L10n.MenuBar.resetFontSizeHelp,
                incrementHelp: L10n.Overlay.increaseFontSizeHelp,
                isDecrementDisabled: model.settings.fontSize <= AppSettings.minFontSize,
                isIncrementDisabled: model.settings.fontSize >= AppSettings.maxFontSize,
                onDecrement: { model.decreaseFontSize() },
                onReset: { model.resetFontSize() },
                onIncrement: { model.increaseFontSize() }
            )

            // Sync offset stepper pill (hidden for podcasts / ads)
            if model.lyricsState != .notApplicable {
                barDivider

                LyriftStepperPill(
                    valueText: formattedOffset(model.userOffset),
                    tone: .lightOnDark,
                    minValueWidth: 36,
                    decrementHelp: L10n.Overlay.delayLyricsHelp,
                    resetHelp: L10n.Overlay.resetOffsetHelp,
                    incrementHelp: L10n.Overlay.advanceLyricsHelp,
                    isDecrementDisabled: !canAdjustOffset || model.userOffset <= -15,
                    isIncrementDisabled: !canAdjustOffset || model.userOffset >= 15,
                    onDecrement: { model.adjustOffset(by: -0.5) },
                    onReset: { model.resetOffset() },
                    onIncrement: { model.adjustOffset(by: 0.5) }
                )
            }

            barDivider

            // Utility cluster
            HStack(spacing: 3) {
                Button {
                    model.openSettingsWindow()
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.lyriftTactile(shape: .circle, tone: .lightOnDark, pressedScale: 0.94))
                .help(L10n.Overlay.openSettingsHelp)
                .accessibilityLabel(L10n.Overlay.openSettingsHelp)

                Button {
                    model.settings.isClickThroughLocked.toggle()
                } label: {
                    Image(systemName: isUnlocked ? "lock.open.fill" : "lock.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isUnlocked ? Color.accentColor : Color.white.opacity(0.88))
                        .frame(width: 24, height: 24)
                        .background {
                            if isUnlocked {
                                Circle()
                                    .fill(Color.accentColor.opacity(0.22))
                                    .overlay(
                                        Circle()
                                            .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 0.5)
                                    )
                            }
                        }
                }
                .buttonStyle(.lyriftTactile(shape: .circle, tone: .lightOnDark, pressedScale: 0.94))
                .help(
                    model.settings.isClickThroughLocked
                        ? L10n.Overlay.releaseOptionToRelockHelp
                        : L10n.Overlay.lockClickThroughHelp
                )
                .accessibilityLabel(
                    model.settings.isClickThroughLocked
                        ? L10n.Overlay.releaseOptionToRelockHelp
                        : L10n.Overlay.lockClickThroughHelp
                )
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background {
            controlBarBackground
        }
    }

    private var controlBarBackground: some View {
        let capsule = Capsule(style: .continuous)

        return ZStack {
            FloatingSurfaceShadow(
                shape: capsule,
                color: Color.black.opacity(0.26),
                radius: 10,
                y: 4
            )

            ZStack {
                LyriftVisualEffectView(
                    material: .popover,
                    blendingMode: .behindWindow,
                    state: .active,
                    isEmphasized: true,
                    allowsWindowDrag: false
                )

                Color.black.opacity(0.22)

                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.10), location: 0.0),
                        .init(color: .clear, location: 0.48)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .clipShape(capsule)
            .overlay {
                capsule.strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75)
            }
        }
    }

    private var barDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.18))
            .frame(width: 0.5, height: 12)
    }

    private func nonMusicSubtitle(for track: Track?) -> String {
        let lower = track?.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if lower.hasPrefix("spotify:episode:") {
            return L10n.Overlay.podcastStatus
        }
        if lower.hasPrefix("spotify:ad:") {
            return L10n.Overlay.advertisementStatus
        }
        return L10n.Overlay.nonMusicStatus
    }

    private func formattedOffset(_ offset: TimeInterval) -> String {
        if abs(offset) < 0.01 { return "0.0s" }
        return String(format: "%+.1fs", offset)
    }
}
