import AppKit
import LyriftCore
import SwiftUI

struct VisualEffectBackground: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    final class DraggableVisualEffectView: NSVisualEffectView {
        override var mouseDownCanMoveWindow: Bool { true }
    }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = DraggableVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.isEmphasized = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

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
    @ViewBuilder
    func lyricsTextEffect(_ effect: TextEffectStyle, isSecondary: Bool = false) -> some View {
        switch effect {
        case .none:
            self
        case .softShadow:
            self.shadow(
                color: .black.opacity(isSecondary ? 0.18 : 0.24),
                radius: isSecondary ? 1.0 : 1.5,
                x: 0,
                y: 1
            )
        case .crispOutline:
            let stroke = Color.black.opacity(isSecondary ? 0.48 : 0.62)
            let d: CGFloat = isSecondary ? 0.6 : 0.8
            self
                .shadow(color: stroke, radius: 0.3, x: d, y: 0)
                .shadow(color: stroke, radius: 0.3, x: -d, y: 0)
                .shadow(color: stroke, radius: 0.3, x: 0, y: d)
                .shadow(color: stroke, radius: 0.3, x: 0, y: -d)
        }
    }
}

private struct FloatingBarButton: View {
    let label: String?
    let systemImage: String?
    let helpText: String
    let action: () -> Void

    @State private var isHovered = false

    init(_ label: String, help: String = "", action: @escaping () -> Void) {
        self.label = label
        self.systemImage = nil
        self.helpText = help
        self.action = action
    }

    init(systemImage: String, help: String = "", action: @escaping () -> Void) {
        self.label = nil
        self.systemImage = systemImage
        self.helpText = help
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Group {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .semibold))
                } else if let label {
                    Text(label)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                }
            }
            .foregroundStyle(.white.opacity(isHovered ? 1.0 : 0.88))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(isHovered ? 0.16 : 0.0))
            )
        }
        .buttonStyle(.plain)
        .help(helpText)
        .onHover { isHovered = $0 }
    }
}

struct FloatingLyricsView: View {
    private static let panelCoordinateSpace = "lyriftPanelSpace"

    let model: AppModel
    var onPillFrameChange: ((CGRect) -> Void)?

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
            return model.isInteractiveMode ? L10n.Overlay.dragHint : nil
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

    var body: some View {
        VStack(spacing: 7) {
            if model.isInteractiveMode {
                interactiveControlBar
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            lyricsContent
                .padding(.horizontal, model.settings.backdropStyle == .frostedPill ? 24 : 16)
                .padding(.vertical, model.settings.backdropStyle == .frostedPill ? 11 : 7)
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
                .overlay {
                    if model.isInteractiveMode {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.42), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                            WindowDragOverlay {
                                model.openSettingsWindow()
                            }
                        }
                    } else if model.settings.backdropStyle == .frostedPill {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.22), Color.white.opacity(0.06)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.75
                            )
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        // Always fill the fixed NSPanel symmetrically so font/width/line changes stay dead-centered.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .coordinateSpace(name: Self.panelCoordinateSpace)
        .animation(.easeInOut(duration: 0.16), value: model.isInteractiveMode)
    }

    @ViewBuilder
    private var lyricsContent: some View {
        VStack(spacing: 4) {
            Text(primaryText)
                .id(primaryTransitionID)
                .font(.lyriftFont(
                    family: model.settings.fontFamily,
                    size: CGFloat(model.settings.fontSize),
                    weight: model.settings.fontWeight
                ))
                .foregroundStyle(primaryColor)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .lyricsTextEffect(model.settings.textEffect, isSecondary: false)
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .offset(y: 5)),
                    removal: .opacity.combined(with: .offset(y: -5))
                ))

            if let secondary = secondaryText, !secondary.isEmpty {
                Text(secondary)
                    .id(secondaryTransitionID)
                    .font(.lyriftFont(
                        family: model.settings.fontFamily,
                        size: CGFloat(max(12, model.settings.fontSize * 0.62)),
                        weight: .medium
                    ))
                    .foregroundStyle(isLyricsFailed ? Color.orange.opacity(0.92) : secondaryColor)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .lyricsTextEffect(model.settings.textEffect, isSecondary: true)
                    .transition(.opacity)
            }
        }
        // Scope lyric-line animations strictly to the text container so VisualEffectBackground
        // and WindowDragOverlay are never needlessly animated on line transitions.
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: primaryTransitionID)
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: secondaryTransitionID)
        .opacity(model.snapshot.status == .paused && !model.isInteractiveMode && !model.isSettingsWindowOpen ? 0.65 : 1.0)
    }

    @ViewBuilder
    private var backdropLayer: some View {
        switch model.settings.backdropStyle {
        case .frostedPill:
            ZStack {
                VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow)
                    .opacity(model.settings.backdropOpacity)
                Color.black.opacity(model.settings.backdropOpacity * 0.40)
            }
        case .shadowTextOnly:
            if model.isInteractiveMode {
                Color.black.opacity(0.28)
            } else {
                Color.clear
            }
        }
    }

    private var interactiveControlBar: some View {
        HStack(spacing: 4) {
            FloatingBarButton(systemImage: "backward.fill", help: L10n.Overlay.previousTrackHelp) {
                model.previousTrack()
            }
            FloatingBarButton(
                systemImage: model.snapshot.status == .playing ? "pause.fill" : "play.fill",
                help: model.snapshot.status == .playing ? L10n.Overlay.pauseHelp : L10n.Overlay.playHelp
            ) {
                model.playPause()
            }
            FloatingBarButton(systemImage: "forward.fill", help: L10n.Overlay.nextTrackHelp) {
                model.nextTrack()
            }

            if isLyricsFailed {
                barDivider
                FloatingBarButton(systemImage: "arrow.clockwise", help: L10n.Overlay.retryLyricsHelp) {
                    model.reloadCurrentLyrics()
                }
            }

            barDivider

            FloatingBarButton("A-", help: L10n.Overlay.decreaseFontSizeHelp) { model.decreaseFontSize() }
            Text("\(Int(model.settings.fontSize))")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.68))
                .frame(minWidth: 18)
            FloatingBarButton("A+", help: L10n.Overlay.increaseFontSizeHelp) { model.increaseFontSize() }

            if model.lyricsState != .notApplicable {
                barDivider

                FloatingBarButton("-0.5s", help: L10n.Overlay.delayLyricsHelp) { model.adjustOffset(by: -0.5) }
                FloatingBarButton(formattedOffset(model.userOffset), help: L10n.Overlay.resetOffsetHelp) {
                    model.resetOffset()
                }
                FloatingBarButton("+0.5s", help: L10n.Overlay.advanceLyricsHelp) { model.adjustOffset(by: 0.5) }
            }

            barDivider

            FloatingBarButton(systemImage: "slider.horizontal.3", help: L10n.Overlay.openSettingsHelp) {
                model.openSettingsWindow()
            }
            FloatingBarButton(
                systemImage: model.settings.isClickThroughLocked ? "lock.fill" : "lock.open.fill",
                help: model.settings.isClickThroughLocked
                    ? L10n.Overlay.releaseOptionToRelockHelp
                    : L10n.Overlay.lockClickThroughHelp
            ) {
                model.settings.isClickThroughLocked.toggle()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule(style: .continuous)
                .fill(Color.black.opacity(0.74))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
                )
        )
        .shadow(color: .black.opacity(0.28), radius: 10, x: 0, y: 4)
    }

    private var barDivider: some View {
        Divider()
            .frame(height: 11)
            .overlay(Color.white.opacity(0.20))
            .padding(.horizontal, 2)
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
