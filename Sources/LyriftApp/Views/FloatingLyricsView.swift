import AppKit
import LyriftCore
import QuartzCore
import SwiftUI

/// Transparent AppKit overlay placed over the lyrics surface in interactive mode so users can
/// drag directly from any lyric text character with first-click support and hand cursor feedback.
struct WindowDragOverlay: NSViewRepresentable {
    let onDoubleClick: () -> Void

    final class DragView: NSView {
        var onDoubleClick: (() -> Void)?
        private var lastCursorBoundsSize: CGSize = .zero

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                lastCursorBoundsSize = bounds.size
                window?.invalidateCursorRects(for: self)
            }
        }

        override func layout() {
            super.layout()
            let currentSize = bounds.size
            if currentSize != lastCursorBoundsSize {
                lastCursorBoundsSize = currentSize
                window?.invalidateCursorRects(for: self)
            }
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

// MARK: - Zero-Wakeup CoreAnimation GPU Karaoke Engine

/// Immutable GPU sweep plan consumed by `KaraokeSweepOverlay` to schedule a single
/// `CAKeyframeAnimation` on WindowServer with 0 Hz main-thread wakeups.
struct KaraokeSweepPlan: Equatable, Sendable {
    let initialProgress: Double
    let duration: TimeInterval
    let keyTimes: [Double]
    let progresses: [Double]

    var shouldAnimate: Bool {
        duration > 0.02
            && keyTimes.count >= 2
            && keyTimes.count == progresses.count
            && ((progresses.last ?? initialProgress) - initialProgress) > 0.001
    }
}

/// Pure, deterministic timeline builder converting word-level (`LyricLine.words`) or line-level
/// lyric timestamps into normalized CoreAnimation keyframe curves.
enum KaraokeTimelineBuilder {
    static let maxAnimationDuration: TimeInterval = 60.0

    static func makePlan(
        for line: LyricLine,
        at currentLyricsTime: TimeInterval,
        lineEndTime: TimeInterval?
    ) -> KaraokeSweepPlan {
        let knots = buildControlPoints(for: line, lineEndTime: lineEndTime)
        guard let finalKnot = knots.last else {
            return KaraokeSweepPlan(initialProgress: 1.0, duration: 0, keyTimes: [0], progresses: [1.0])
        }

        let safeNow = currentLyricsTime.isFinite ? currentLyricsTime : line.time
        let startProgress = sampleProgress(in: knots, at: safeNow)
        let remaining = finalKnot.time - safeNow

        if remaining <= 0.02 || startProgress >= 0.999 {
            return KaraokeSweepPlan(
                initialProgress: startProgress,
                duration: 0,
                keyTimes: [0.0],
                progresses: [startProgress]
            )
        }

        let duration = min(maxAnimationDuration, remaining)
        var keyTimes: [Double] = [0.0]
        var progresses: [Double] = [startProgress]

        for knot in knots where knot.time > safeNow && knot.time <= finalKnot.time {
            let kt = min(1.0, max(0.0, (knot.time - safeNow) / duration))
            let prog = min(1.0, max(startProgress, knot.progress))
            appendKeyframe(keyTime: kt, progress: prog, keyTimes: &keyTimes, progresses: &progresses)
        }

        if let lastKt = keyTimes.last, lastKt < 0.9999 {
            appendKeyframe(keyTime: 1.0, progress: 1.0, keyTimes: &keyTimes, progresses: &progresses)
        } else if !progresses.isEmpty {
            progresses[progresses.count - 1] = 1.0
        }

        return KaraokeSweepPlan(
            initialProgress: startProgress,
            duration: duration,
            keyTimes: keyTimes,
            progresses: progresses
        )
    }

    /// Splits a `[0, 1]` sweep plan into sequential top-row (`[0, 0.5]`) and bottom-row (`[0.5, 1.0]`)
    /// GPU plans for 2-line wrapped lyrics so the sweep flows cleanly across line 1 then line 2.
    static func splitForTwoLines(_ plan: KaraokeSweepPlan) -> (top: KaraokeSweepPlan, bottom: KaraokeSweepPlan) {
        let splitPoint = 0.5
        let topInitial = min(1.0, max(0.0, plan.initialProgress / splitPoint))
        let bottomInitial = min(1.0, max(0.0, (plan.initialProgress - splitPoint) / (1.0 - splitPoint)))

        guard plan.shouldAnimate else {
            return (
                KaraokeSweepPlan(initialProgress: topInitial, duration: 0, keyTimes: [0], progresses: [topInitial]),
                KaraokeSweepPlan(initialProgress: bottomInitial, duration: 0, keyTimes: [0], progresses: [bottomInitial])
            )
        }

        var expandedTimes: [Double] = []
        var expandedProgresses: [Double] = []
        expandedTimes.reserveCapacity(plan.keyTimes.count + 1)
        expandedProgresses.reserveCapacity(plan.progresses.count + 1)

        for i in plan.keyTimes.indices {
            let kt = plan.keyTimes[i]
            let prog = plan.progresses[i]
            if i > 0 {
                let prevKt = plan.keyTimes[i - 1]
                let prevProg = plan.progresses[i - 1]
                if prevProg < splitPoint && prog > splitPoint {
                    let frac = (splitPoint - prevProg) / (prog - prevProg)
                    let midKt = prevKt + frac * (kt - prevKt)
                    expandedTimes.append(midKt)
                    expandedProgresses.append(splitPoint)
                }
            }
            expandedTimes.append(kt)
            expandedProgresses.append(prog)
        }

        let topProgresses = expandedProgresses.map { min(1.0, max(0.0, $0 / splitPoint)) }
        let bottomProgresses = expandedProgresses.map { min(1.0, max(0.0, ($0 - splitPoint) / (1.0 - splitPoint))) }

        return (
            KaraokeSweepPlan(
                initialProgress: topInitial,
                duration: plan.duration,
                keyTimes: expandedTimes,
                progresses: topProgresses
            ),
            KaraokeSweepPlan(
                initialProgress: bottomInitial,
                duration: plan.duration,
                keyTimes: expandedTimes,
                progresses: bottomProgresses
            )
        )
    }

    private struct ControlPoint {
        let time: TimeInterval
        let progress: Double
    }

    private static func buildControlPoints(for line: LyricLine, lineEndTime: TimeInterval?) -> [ControlPoint] {
        if let words = line.words, !words.isEmpty {
            let weights = words.map { visualWeight(for: $0.text) }
            let totalWeight = weights.reduce(0, +)
            if totalWeight > 0 {
                var points: [ControlPoint] = []
                points.reserveCapacity(words.count * 2 + 1)

                var cursorTime = min(line.time, words[0].startTime)
                points.append(ControlPoint(time: cursorTime, progress: 0.0))

                var completedWeight = 0.0
                for index in words.indices {
                    let word = words[index]
                    let weight = weights[index]
                    guard weight > 0 else { continue }

                    let start = max(cursorTime, word.startTime)
                    let rawEnd: TimeInterval
                    if word.duration > 0 {
                        rawEnd = word.startTime + word.duration
                    } else if index + 1 < words.count, words[index + 1].startTime > word.startTime {
                        rawEnd = words[index + 1].startTime
                    } else if let lineEndTime, lineEndTime.isFinite, lineEndTime > word.startTime {
                        rawEnd = lineEndTime
                    } else {
                        rawEnd = word.startTime
                    }
                    let end = max(start, rawEnd)

                    let prevProgress = min(1.0, max(0.0, completedWeight / totalWeight))
                    completedWeight += weight
                    let nextProgress = min(1.0, max(0.0, completedWeight / totalWeight))

                    if start > cursorTime + 0.0005 {
                        points.append(ControlPoint(time: start, progress: prevProgress))
                    }
                    points.append(ControlPoint(time: end, progress: nextProgress))
                    cursorTime = end
                }

                if let last = points.last, last.progress < 1.0 {
                    points.append(ControlPoint(time: last.time, progress: 1.0))
                }
                return points
            }
        }

        let start = line.time
        let end: TimeInterval
        if let lineEndTime, lineEndTime.isFinite, lineEndTime > start + 0.05 {
            end = lineEndTime
        } else {
            end = start + 4.0
        }
        return [
            ControlPoint(time: start, progress: 0.0),
            ControlPoint(time: end, progress: 1.0)
        ]
    }

    private static func sampleProgress(in points: [ControlPoint], at time: TimeInterval) -> Double {
        guard let first = points.first, let last = points.last else { return 0.0 }
        if time <= first.time { return first.progress }
        if time >= last.time { return last.progress }

        for index in 1..<points.count {
            let previous = points[index - 1]
            let current = points[index]
            if time <= current.time {
                let span = current.time - previous.time
                guard span > 0.00001 else { return current.progress }
                let fraction = (time - previous.time) / span
                return min(1.0, max(0.0, previous.progress + fraction * (current.progress - previous.progress)))
            }
        }
        return last.progress
    }

    private static func appendKeyframe(
        keyTime: Double,
        progress: Double,
        keyTimes: inout [Double],
        progresses: inout [Double]
    ) {
        if let lastKt = keyTimes.last, abs(keyTime - lastKt) < 0.0001 {
            if keyTimes.count >= 2, abs(keyTimes[keyTimes.count - 2] - lastKt) < 0.0001 {
                progresses[progresses.count - 1] = progress
                return
            }
            if let lastProg = progresses.last, abs(progress - lastProg) < 0.0001 {
                return
            }
        }
        keyTimes.append(keyTime)
        progresses.append(progress)
    }

    private static func visualWeight(for text: String) -> Double {
        var total = 0.0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x2E80...0x9FFF).contains(v)
                || (0xAC00...0xD7AF).contains(v)
                || (0xF900...0xFAFF).contains(v)
                || (0xFE30...0xFE4F).contains(v)
                || (0xFF00...0xFF60).contains(v)
            {
                total += 1.75
            } else if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                total += 0.45
            } else {
                total += 1.0
            }
        }
        return total
    }
}

private struct KaraokeSyncSignature: Equatable {
    let lineID: String
    let lineTimeMs: Int
    let effectiveOffsetMs: Int
    let lrcOffsetMs: Int
    let snapshotCapturedAt: Date
    let nextTransitionTimeMs: Int?
}

private struct KaraokeRenderStyleSignature: Equatable {
    let text: String
    let fontFamily: LyricsFontFamily
    let fontSize: Double
    let fontWeight: LyricsFontWeight
    let primaryColor: RGBAColor
    let textEffect: TextEffectStyle
    let isLightGlassSurface: Bool
}

private struct KaraokeHighlightTextView: View {
    let style: KaraokeRenderStyleSignature

    private var primaryColor: Color {
        Color(rgba: style.primaryColor)
    }

    private var tracking: CGFloat {
        style.fontFamily == .monospaced ? 0 : 0.15
    }

    var body: some View {
        Text(style.text)
            .font(.lyriftFont(
                family: style.fontFamily,
                size: CGFloat(style.fontSize),
                weight: style.fontWeight
            ))
            .tracking(tracking)
            .lineSpacing(2)
            .foregroundStyle(primaryColor)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.75)
            .lyriftTextEffect(style.textEffect, isSecondary: false)
            .shadow(
                color: style.isLightGlassSurface ? .clear : primaryColor.opacity(0.24),
                radius: 5,
                x: 0,
                y: 0
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}

private final class KaraokeNonInteractiveFlippedView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Pure CoreAnimation `NSViewRepresentable` that masks an exact SwiftUI highlight layer behind
/// GPU-driven `CAGradientLayer` wipes driven by one `CAKeyframeAnimation` per lyric line.
private struct KaraokeSweepOverlay: NSViewRepresentable {
    let plan: KaraokeSweepPlan
    let syncSignature: KaraokeSyncSignature
    let styleSignature: KaraokeRenderStyleSignature
    let fontSize: CGFloat

    final class SweepContainerNSView: NSView {
        private static let sweepAnimationKey = "lyrift.karaoke.sweep"

        private let maskedContainerView = KaraokeNonInteractiveFlippedView(frame: .zero)
        private let hostingView: NSHostingView<KaraokeHighlightTextView>

        private let maskHostLayer = CALayer()
        private let topClipLayer = CALayer()
        private let topWipeLayer = CAGradientLayer()
        private let bottomClipLayer = CALayer()
        private let bottomWipeLayer = CAGradientLayer()

        private var plan: KaraokeSweepPlan
        private var planCreatedMediaTime: CFTimeInterval
        private var lastSyncSignature: KaraokeSyncSignature?
        private var lastStyleSignature: KaraokeRenderStyleSignature?
        private var fontSize: CGFloat
        private var lastLayoutSize: CGSize = .zero
        private var lastBackingScale: CGFloat = 0

        override var isFlipped: Bool { true }
        override var isOpaque: Bool { false }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        init(
            plan: KaraokeSweepPlan,
            syncSignature: KaraokeSyncSignature,
            styleSignature: KaraokeRenderStyleSignature,
            fontSize: CGFloat
        ) {
            self.hostingView = NSHostingView(rootView: KaraokeHighlightTextView(style: styleSignature))
            self.plan = plan
            self.planCreatedMediaTime = CACurrentMediaTime()
            self.lastSyncSignature = syncSignature
            self.lastStyleSignature = styleSignature
            self.fontSize = fontSize
            super.init(frame: .zero)
            configureHierarchy()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func configure(
            plan: KaraokeSweepPlan,
            syncSignature: KaraokeSyncSignature,
            styleSignature: KaraokeRenderStyleSignature,
            fontSize: CGFloat
        ) {
            let fontChanged = abs(self.fontSize - fontSize) > 0.25
            self.fontSize = fontSize

            if styleSignature != lastStyleSignature {
                lastStyleSignature = styleSignature
                hostingView.rootView = KaraokeHighlightTextView(style: styleSignature)
            }

            if syncSignature != lastSyncSignature {
                lastSyncSignature = syncSignature
                self.plan = plan
                self.planCreatedMediaTime = CACurrentMediaTime()
                rebuildMaskAndAnimations()
            } else if fontChanged {
                rebuildMaskAndAnimations()
            }
        }

        func tearDown() {
            topWipeLayer.removeAllAnimations()
            bottomWipeLayer.removeAllAnimations()
            maskedContainerView.layer?.mask = nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                needsLayout = true
            } else {
                topWipeLayer.removeAllAnimations()
                bottomWipeLayer.removeAllAnimations()
            }
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            needsLayout = true
        }

        override func layout() {
            super.layout()
            maskedContainerView.frame = bounds
            hostingView.frame = maskedContainerView.bounds

            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
            let sizeChanged = abs(bounds.width - lastLayoutSize.width) > 0.5
                || abs(bounds.height - lastLayoutSize.height) > 0.5
            let scaleChanged = abs(scale - lastBackingScale) > 0.01

            if sizeChanged || scaleChanged {
                lastLayoutSize = bounds.size
                lastBackingScale = scale
                rebuildMaskAndAnimations()
            }
        }

        private func configureHierarchy() {
            wantsLayer = true
            clipsToBounds = false
            layer?.masksToBounds = false
            layer?.backgroundColor = nil

            maskedContainerView.wantsLayer = true
            maskedContainerView.clipsToBounds = false
            maskedContainerView.layer?.masksToBounds = false
            maskedContainerView.layer?.backgroundColor = nil
            maskedContainerView.autoresizingMask = [.width, .height]

            hostingView.sizingOptions = []
            hostingView.clipsToBounds = false
            hostingView.wantsLayer = true
            hostingView.layer?.backgroundColor = NSColor.clear.cgColor
            hostingView.layer?.masksToBounds = false
            hostingView.autoresizingMask = [.width, .height]

            maskedContainerView.addSubview(hostingView)
            addSubview(maskedContainerView)

            let opaqueWhite = CGColor(gray: 1.0, alpha: 1.0)
            let clearWhite = CGColor(gray: 1.0, alpha: 0.0)
            for wipeLayer in [topWipeLayer, bottomWipeLayer] {
                wipeLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
                wipeLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
                wipeLayer.colors = [opaqueWhite, opaqueWhite, clearWhite]
            }

            topClipLayer.masksToBounds = true
            topClipLayer.addSublayer(topWipeLayer)

            bottomClipLayer.masksToBounds = true
            bottomClipLayer.addSublayer(bottomWipeLayer)

            maskHostLayer.masksToBounds = false
            maskHostLayer.addSublayer(topClipLayer)
            maskHostLayer.addSublayer(bottomClipLayer)
            maskedContainerView.layer?.mask = maskHostLayer
        }

        private func rebuildMaskAndAnimations() {
            let width = bounds.width
            let height = bounds.height
            guard width > 1, height > 1 else {
                topWipeLayer.removeAllAnimations()
                bottomWipeLayer.removeAllAnimations()
                return
            }

            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
            let horizontalBleed: CGFloat = 8
            let verticalBleed: CGFloat = 14
            let clipWidth = width + horizontalBleed * 2
            let featherWidth = min(26, max(10, width * 0.06))
            let wipeWidth = clipWidth + featherWidth
            let solidStop = Double(clipWidth / wipeWidth)
            let isTwoLine = height > max(20, fontSize * 1.72)

            CATransaction.begin()
            CATransaction.setDisableActions(true)

            maskHostLayer.contentsScale = scale
            maskHostLayer.frame = bounds
            if maskedContainerView.layer?.mask !== maskHostLayer {
                maskedContainerView.layer?.mask = maskHostLayer
            }

            for layer in [topClipLayer, topWipeLayer, bottomClipLayer, bottomWipeLayer] {
                layer.contentsScale = scale
            }

            let locations: [NSNumber] = [0.0, NSNumber(value: solidStop), 1.0]
            topWipeLayer.locations = locations
            bottomWipeLayer.locations = locations

            if isTwoLine {
                let splitY = (height * 0.5).rounded()
                let topHeight = splitY + verticalBleed
                let bottomHeight = (height - splitY) + verticalBleed

                topClipLayer.frame = CGRect(x: -horizontalBleed, y: -verticalBleed, width: clipWidth, height: topHeight)
                topWipeLayer.frame = CGRect(x: -wipeWidth, y: 0, width: wipeWidth, height: topHeight)

                bottomClipLayer.isHidden = false
                bottomClipLayer.frame = CGRect(x: -horizontalBleed, y: splitY, width: clipWidth, height: bottomHeight)
                bottomWipeLayer.frame = CGRect(x: -wipeWidth, y: 0, width: wipeWidth, height: bottomHeight)

                let split = KaraokeTimelineBuilder.splitForTwoLines(plan)
                applyPlan(split.top, to: topWipeLayer, travelWidth: wipeWidth)
                applyPlan(split.bottom, to: bottomWipeLayer, travelWidth: wipeWidth)
            } else {
                let fullHeight = height + verticalBleed * 2
                topClipLayer.frame = CGRect(x: -horizontalBleed, y: -verticalBleed, width: clipWidth, height: fullHeight)
                topWipeLayer.frame = CGRect(x: -wipeWidth, y: 0, width: wipeWidth, height: fullHeight)

                bottomClipLayer.isHidden = true
                bottomWipeLayer.removeAllAnimations()

                applyPlan(plan, to: topWipeLayer, travelWidth: wipeWidth)
            }

            CATransaction.commit()
        }

        private func applyPlan(_ subPlan: KaraokeSweepPlan, to wipeLayer: CAGradientLayer, travelWidth: CGFloat) {
            wipeLayer.removeAnimation(forKey: Self.sweepAnimationKey)
            guard travelWidth > 0 else { return }

            let now = CACurrentMediaTime()
            let elapsed = max(0, now - planCreatedMediaTime)

            if !subPlan.shouldAnimate || elapsed >= subPlan.duration {
                let resolvedProgress = subPlan.shouldAnimate
                    ? (subPlan.progresses.last ?? 1.0)
                    : subPlan.initialProgress
                let tx = CGFloat(min(1.0, max(0.0, resolvedProgress))) * travelWidth
                wipeLayer.transform = CATransform3DMakeTranslation(tx, 0, 0)
                return
            }

            let initialTx = CGFloat(min(1.0, max(0.0, subPlan.initialProgress))) * travelWidth
            wipeLayer.transform = CATransform3DMakeTranslation(initialTx, 0, 0)

            let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
            animation.values = subPlan.progresses.map { NSNumber(value: Double(CGFloat($0) * travelWidth)) }
            animation.keyTimes = subPlan.keyTimes.map { NSNumber(value: $0) }
            animation.duration = subPlan.duration
            animation.calculationMode = .linear
            animation.fillMode = .both
            animation.isRemovedOnCompletion = false
            animation.beginTime = wipeLayer.convertTime(planCreatedMediaTime, from: nil)
            wipeLayer.add(animation, forKey: Self.sweepAnimationKey)
        }
    }

    func makeNSView(context: Context) -> SweepContainerNSView {
        SweepContainerNSView(
            plan: plan,
            syncSignature: syncSignature,
            styleSignature: styleSignature,
            fontSize: fontSize
        )
    }

    func updateNSView(_ nsView: SweepContainerNSView, context: Context) {
        nsView.configure(
            plan: plan,
            syncSignature: syncSignature,
            styleSignature: styleSignature,
            fontSize: fontSize
        )
    }

    static func dismantleNSView(_ nsView: SweepContainerNSView, coordinator: ()) {
        nsView.tearDown()
    }
}

/// Casts an outer-only floating elevation shadow behind a translucent `.behindWindow` glass surface
/// using a cached CoreAnimation `CALayer` + `evenOdd` cutout mask instead of a SwiftUI
/// `.compositingGroup()` + `.blendMode(.destinationOut)` offscreen pass.
private struct FloatingSurfaceShadow: View {
    let cornerRadius: CGFloat?
    let color: Color
    let radius: CGFloat
    let y: CGFloat

    private var bleed: CGFloat {
        LyriftOuterShadowView.recommendedBleed(radius: radius, y: y)
    }

    var body: some View {
        LyriftOuterShadowView(
            cornerRadius: cornerRadius,
            color: color,
            radius: radius,
            y: y,
            contentInset: bleed
        )
        .padding(-bleed)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Apple-style pure-GPU depth glide modifier for cinema-grade lyric line transitions
/// without per-frame CoreImage/Metal Gaussian blur texture reallocations.
private struct LyricDepthGlideModifier: ViewModifier {
    let opacity: Double
    let offsetY: CGFloat
    let scale: CGFloat

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .offset(y: offsetY)
            .opacity(opacity)
    }
}

struct FloatingLyricsView: View {
    private static let panelCoordinateSpace = "lyriftPanelSpace"
    private static let pillCornerRadius: CGFloat = 18

    /// Outer padding aligned 1:1 with `FloatingLyricsPanelController.shadowClearance*`
    /// (`H: 32, T: 20, B: 34`) so outer drop shadows never clip on light wallpapers.
    static let panelHorizontalPadding: CGFloat = 32
    static let panelTopPadding: CGFloat = 20
    static let panelBottomPadding: CGFloat = 34
    static let controlBarAllowance: CGFloat = 42

    let model: AppModel
    var onPillFrameChange: ((CGRect) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: AppModel, onPillFrameChange: ((CGRect) -> Void)? = nil) {
        self.model = model
        self.onPillFrameChange = onPillFrameChange
    }

    /// Relative-luminance light frosted glass detection shared with `FloatingLyricsPanelController`
    /// and `AppDelegate`: activates for `LyricsStylePreset.lightFrosted` as well as custom dark-ink palettes.
    static func isLightGlassSurface(for settings: AppSettings) -> Bool {
        guard settings.backdropStyle == .frostedPill else { return false }
        let luminance = 0.2126 * settings.primaryColor.red
            + 0.7152 * settings.primaryColor.green
            + 0.0722 * settings.primaryColor.blue
        return luminance < 0.42
    }

    private var isLightGlassSurface: Bool {
        Self.isLightGlassSurface(for: model.settings)
    }

    private var controlTone: LyriftControlTone {
        isLightGlassSurface ? .darkOnLight : .lightOnDark
    }

    private var controlPrimaryInk: Color {
        isLightGlassSurface
            ? Color(red: 0.10, green: 0.11, blue: 0.14, opacity: 0.92)
            : Color.white.opacity(0.90)
    }

    private var controlPlayInk: Color {
        isLightGlassSurface
            ? Color(red: 0.08, green: 0.09, blue: 0.12, opacity: 0.96)
            : Color.white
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

    private var isDodgedOpacityActive: Bool {
        model.isCursorDodging && !model.isInteractiveMode
    }

    private var primaryTracking: CGFloat {
        model.settings.fontFamily == .monospaced ? 0 : 0.15
    }

    private var secondaryTracking: CGFloat {
        model.settings.fontFamily == .monospaced ? 0 : 0.1
    }

    private var romanizationText: String? {
        guard model.settings.showRomanization,
              case .loaded(let doc, _) = model.lyricsState,
              doc.kind == .synced,
              let raw = model.currentFrame.currentLine?.romanization
        else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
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

        switch model.lyricsState {
        case .idle:
            return nil
        case .failed:
            return model.isInteractiveMode
                ? L10n.Overlay.lyricsFetchFailedHint
                : L10n.Overlay.lyricsFetchFailedLockedHint
        case .notApplicable:
            return model.settings.displayMode == .dualLine ? nonMusicSubtitle(for: model.snapshot.track) : nil
        case .loading:
            return model.settings.displayMode == .dualLine ? L10n.Overlay.searchingLyrics : nil
        case .notFound:
            return model.settings.displayMode == .dualLine ? L10n.Overlay.noSyncedLyrics : nil
        case .loaded(let doc, _):
            if model.settings.displayMode == .singleLine {
                if doc.kind == .synced,
                   model.settings.showTranslation,
                   let translation = model.currentFrame.currentLine?.translation,
                   !translation.isEmpty
                {
                    return translation
                }
                return nil
            }

            switch doc.kind {
            case .instrumental:
                return model.snapshot.track?.displayTitle
            case .plain:
                return L10n.Overlay.plainLyricsNotice
            case .synced:
                if model.settings.showTranslation,
                   let translation = model.currentFrame.currentLine?.translation,
                   !translation.isEmpty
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
        }
    }

    private var activeKaraokeContext: (line: LyricLine, doc: LyricsDocument)? {
        guard model.settings.enableKaraokeHighlight,
              !reduceMotion,
              model.shouldDisplayOverlay,
              model.snapshot.status == .playing,
              case .loaded(let doc, _) = model.lyricsState,
              doc.kind == .synced,
              let line = model.currentFrame.currentLine,
              !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }
        return (line, doc)
    }

    private var lineIndexToken: String {
        model.currentFrame.currentIndex.map(String.init) ?? "none"
    }

    private var romanizationTransitionID: String {
        "romaji-\(lineIndexToken)-\(romanizationText ?? "")"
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
                active: LyricDepthGlideModifier(opacity: 0, offsetY: 6, scale: 0.98),
                identity: LyricDepthGlideModifier(opacity: 1, offsetY: 0, scale: 1.0)
            ),
            removal: .modifier(
                active: LyricDepthGlideModifier(opacity: 0, offsetY: -5, scale: 0.985),
                identity: LyricDepthGlideModifier(opacity: 1, offsetY: 0, scale: 1.0)
            )
        )
    }

    private var secondaryLineTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .modifier(
                active: LyricDepthGlideModifier(opacity: 0, offsetY: 3, scale: 0.99),
                identity: LyricDepthGlideModifier(opacity: 1, offsetY: 0, scale: 1.0)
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

    private var toastTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .opacity
            .combined(with: .scale(scale: 0.92, anchor: .bottom))
            .combined(with: .offset(y: 4))
    }

    var body: some View {
        VStack(spacing: 8) {
            if model.isInteractiveMode {
                interactiveControlBar
                    .transition(controlBarTransition)
            } else if let toast = model.hudToast {
                hudToastBadge(toast)
                    .id(toast.id)
                    .transition(toastTransition)
            }

            lyricsPill
                .overlay(alignment: .top) {
                    if model.isInteractiveMode, let toast = model.hudToast {
                        hudToastBadge(toast)
                            .id(toast.id)
                            .padding(.top, 6)
                            .transition(toastTransition)
                    }
                }
        }
        // Always fill the fixed NSPanel symmetrically so font/width/line changes stay dead-centered.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.horizontal, Self.panelHorizontalPadding)
        .padding(.top, Self.panelTopPadding)
        .padding(.bottom, Self.panelBottomPadding)
        .coordinateSpace(name: Self.panelCoordinateSpace)
        .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: model.isInteractiveMode)
        .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: model.hudToast?.id)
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
                        .fill(isLightGlassSurface ? Color.black.opacity(0.24) : Color.white.opacity(0.42))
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
                    .accessibilityHidden(true)
                }
            }
            .opacity(isDodgedOpacityActive ? model.settings.hoverFadeOpacity : 1.0)
            .animation(LyriftMotion.micro, value: isDodgedOpacityActive)
    }

    @ViewBuilder
    private var lyricsContent: some View {
        let lyricAnimation = reduceMotion ? LyriftMotion.micro : LyriftMotion.gentle

        VStack(spacing: 5) {
            if let romanization = romanizationText {
                ZStack {
                    Text(romanization)
                        .id(romanizationTransitionID)
                        .font(.lyriftFont(
                            family: model.settings.fontFamily,
                            size: CGFloat(max(11, model.settings.fontSize * 0.46)),
                            weight: .medium
                        ))
                        .tracking(secondaryTracking)
                        .foregroundStyle(secondaryColor.opacity(0.88))
                        .multilineTextAlignment(.center)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .truncationMode(.tail)
                        .lyriftTextEffect(model.settings.textEffect, isSecondary: true)
                        .transition(secondaryLineTransition)
                }
            }

            // Each row is a ZStack so the outgoing and incoming line overlap during the transition
            // instead of stacking vertically, which briefly doubled the pill height and clipped it.
            ZStack {
                primaryLyricView
                    .id(primaryTransitionID)
                    .transition(primaryLineTransition)
            }

            if let secondary = secondaryText, !secondary.isEmpty {
                ZStack {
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
                        .minimumScaleFactor(0.85)
                        .truncationMode(.tail)
                        .lyriftTextEffect(model.settings.textEffect, isSecondary: true)
                        .transition(secondaryLineTransition)
                }
            }
        }
        // Scope lyric-line animations strictly to the text container so glass materials
        // and WindowDragOverlay are never needlessly animated on line transitions.
        .animation(lyricAnimation, value: romanizationTransitionID)
        .animation(lyricAnimation, value: primaryTransitionID)
        .animation(lyricAnimation, value: secondaryTransitionID)
        .opacity(isPausedDimmed ? 0.64 : 1.0)
        .scaleEffect(isPausedDimmed && !reduceMotion ? 0.992 : 1.0)
        .animation(lyricAnimation, value: isPausedDimmed)
    }

    @ViewBuilder
    private var primaryLyricView: some View {
        if let context = activeKaraokeContext {
            let line = context.line
            let doc = context.doc
            let currentLyricsTime = model.estimatedEffectiveLyricsTime() + doc.lrcOffset
            let lineEndTime = resolvedLineEndTime(for: line, doc: doc)
            let plan = KaraokeTimelineBuilder.makePlan(
                for: line,
                at: currentLyricsTime,
                lineEndTime: lineEndTime
            )
            let syncSignature = KaraokeSyncSignature(
                lineID: line.id,
                lineTimeMs: Int((line.time * 1000).rounded()),
                effectiveOffsetMs: Int((model.effectiveLyricsOffset * 1000).rounded()),
                lrcOffsetMs: Int((doc.lrcOffset * 1000).rounded()),
                snapshotCapturedAt: model.snapshot.capturedAt,
                nextTransitionTimeMs: model.currentFrame.nextTransitionTime.map { Int(($0 * 1000).rounded()) }
            )
            let styleSignature = KaraokeRenderStyleSignature(
                text: primaryText,
                fontFamily: model.settings.fontFamily,
                fontSize: model.settings.fontSize,
                fontWeight: model.settings.fontWeight,
                primaryColor: model.settings.primaryColor,
                textEffect: model.settings.textEffect,
                isLightGlassSurface: isLightGlassSurface
            )

            styledPrimaryText(color: primaryColor.opacity(isLightGlassSurface ? 0.36 : 0.46))
                .overlay {
                    KaraokeSweepOverlay(
                        plan: plan,
                        syncSignature: syncSignature,
                        styleSignature: styleSignature,
                        fontSize: CGFloat(model.settings.fontSize)
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
        } else {
            styledPrimaryText(color: primaryColor)
        }
    }

    private func styledPrimaryText(color: Color) -> some View {
        Text(primaryText)
            .font(.lyriftFont(
                family: model.settings.fontFamily,
                size: CGFloat(model.settings.fontSize),
                weight: model.settings.fontWeight
            ))
            .tracking(primaryTracking)
            .lineSpacing(2)
            .foregroundStyle(color)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.75)
            .lyriftTextEffect(model.settings.textEffect, isSecondary: false)
    }

    private func resolvedLineEndTime(for line: LyricLine, doc: LyricsDocument) -> TimeInterval? {
        if let nextTransition = model.currentFrame.nextTransitionTime {
            return nextTransition + doc.lrcOffset + model.effectiveLyricsOffset
        }
        if let words = line.words, let lastWordEnd = words.map(\.endTime).max(), lastWordEnd > line.time {
            return lastWordEnd
        }
        if let duration = model.snapshot.track?.duration, duration > line.time {
            return min(duration, line.time + 8.0)
        }
        return line.time + 4.0
    }

    @ViewBuilder
    private var backdropLayer: some View {
        let pillShape = RoundedRectangle(cornerRadius: Self.pillCornerRadius, style: .continuous)

        switch model.settings.backdropStyle {
        case .frostedPill:
            ZStack {
                FloatingSurfaceShadow(
                    cornerRadius: Self.pillCornerRadius,
                    color: Color.black.opacity(isLightGlassSurface ? 0.18 : 0.28),
                    radius: 14,
                    y: 5
                )

                LyriftGlassPillSurface(
                    opacity: model.settings.backdropOpacity,
                    cornerRadius: Self.pillCornerRadius,
                    isInteractive: model.isInteractiveMode,
                    blendingMode: .behindWindow,
                    material: .hudWindow,
                    allowsWindowDrag: model.isInteractiveMode,
                    isLightAppearance: isLightGlassSurface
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

    private func hudToastBadge(_ toast: HUDToast) -> some View {
        HStack(spacing: 5.5) {
            if let symbolName = toast.symbolName, !symbolName.isEmpty {
                Image(systemName: symbolName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isLightGlassSurface ? Color.accentColor : Color.white.opacity(0.94))
            }

            Text(toast.text)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(controlPrimaryInk)
                .lineLimit(1)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5.5)
        .background {
            controlBarBackground
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }

    private var interactiveControlBar: some View {
        let isPlaying = model.snapshot.status == .playing
        let isUnlocked = !model.settings.isClickThroughLocked
        let canAdjustOffset = model.canAdjustTimingOffsetInUI
        let playFill = isLightGlassSurface ? Color.black.opacity(0.08) : Color.white.opacity(0.16)
        let playStroke = isLightGlassSurface ? Color.black.opacity(0.14) : Color.white.opacity(0.22)

        return HStack(spacing: 6) {
            // Playback cluster
            HStack(spacing: 2) {
                Button {
                    model.previousTrack()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(controlPrimaryInk)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.lyriftTactile(shape: .circle, tone: controlTone, pressedScale: 0.94))
                .help(L10n.Overlay.previousTrackHelp)
                .accessibilityLabel(L10n.Overlay.previousTrackHelp)

                Button {
                    model.playPause()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(controlPlayInk)
                        .offset(x: isPlaying ? 0 : 0.75)
                        .frame(width: 26, height: 26)
                        .background(
                            Circle()
                                .fill(playFill)
                                .overlay(
                                    Circle()
                                        .strokeBorder(playStroke, lineWidth: 0.5)
                                )
                        )
                }
                .buttonStyle(.lyriftTactile(shape: .circle, tone: controlTone, pressedScale: 0.94))
                .help(isPlaying ? L10n.Overlay.pauseHelp : L10n.Overlay.playHelp)
                .accessibilityLabel(isPlaying ? L10n.Overlay.pauseHelp : L10n.Overlay.playHelp)

                Button {
                    model.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(controlPrimaryInk)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.lyriftTactile(shape: .circle, tone: controlTone, pressedScale: 0.94))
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
                .buttonStyle(.lyriftTactile(shape: .circle, tone: controlTone, pressedScale: 0.94))
                .help(L10n.Overlay.retryLyricsHelp)
                .accessibilityLabel(L10n.Overlay.retryLyricsHelp)
            }

            barDivider

            // Font size stepper pill (center click resets to default)
            LyriftStepperPill(
                valueText: "\(Int(model.settings.fontSize.rounded()))",
                tone: controlTone,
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

            // Sync offset stepper pill (hidden for podcasts / ads; disabled for plain / instrumental)
            if model.lyricsState != .notApplicable {
                barDivider

                LyriftStepperPill(
                    valueText: LyricsFormatting.formattedOffset(model.userOffset),
                    tone: controlTone,
                    minValueWidth: 36,
                    decrementHelp: L10n.Overlay.delayLyricsHelp,
                    resetHelp: L10n.Overlay.resetOffsetHelp,
                    incrementHelp: L10n.Overlay.advanceLyricsHelp,
                    isEnabled: canAdjustOffset,
                    isDecrementDisabled: !(canAdjustOffset && model.userOffset > -15),
                    isIncrementDisabled: !(canAdjustOffset && model.userOffset < 15),
                    onDecrement: { model.adjustOffset(by: -AppModel.offsetStep(for: NSEvent.modifierFlags)) },
                    onReset: { model.resetOffset() },
                    onIncrement: { model.adjustOffset(by: AppModel.offsetStep(for: NSEvent.modifierFlags)) }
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
                        .foregroundStyle(controlPrimaryInk)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.lyriftTactile(shape: .circle, tone: controlTone, pressedScale: 0.94))
                .help(L10n.Overlay.openSettingsHelp)
                .accessibilityLabel(L10n.Overlay.openSettingsHelp)

                Button {
                    model.settings.isClickThroughLocked.toggle()
                } label: {
                    Image(systemName: isUnlocked ? "lock.open.fill" : "lock.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isUnlocked ? Color.accentColor : controlPrimaryInk)
                        .frame(width: 24, height: 24)
                        .background {
                            if isUnlocked {
                                Circle()
                                    .fill(Color.accentColor.opacity(isLightGlassSurface ? 0.16 : 0.22))
                                    .overlay(
                                        Circle()
                                            .strokeBorder(
                                                Color.accentColor.opacity(isLightGlassSurface ? 0.36 : 0.45),
                                                lineWidth: 0.5
                                            )
                                    )
                            }
                        }
                }
                .buttonStyle(.lyriftTactile(shape: .circle, tone: controlTone, pressedScale: 0.94))
                .help(
                    model.settings.isClickThroughLocked
                        ? L10n.Overlay.unlockClickThroughHelp
                        : L10n.Overlay.lockClickThroughHelp
                )
                .accessibilityLabel(
                    model.settings.isClickThroughLocked
                        ? L10n.Overlay.unlockClickThroughHelp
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
                cornerRadius: nil,
                color: Color.black.opacity(isLightGlassSurface ? 0.15 : 0.26),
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
                .environment(\.colorScheme, isLightGlassSurface ? .light : .dark)

                if isLightGlassSurface {
                    Color.white.opacity(0.56)

                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(0.40), location: 0.0),
                            .init(color: .clear, location: 0.52)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                } else {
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
            }
            .clipShape(capsule)
            .overlay {
                capsule.strokeBorder(
                    isLightGlassSurface ? Color.black.opacity(0.14) : Color.white.opacity(0.24),
                    lineWidth: 0.75
                )
            }
        }
    }

    private var barDivider: some View {
        Rectangle()
            .fill(isLightGlassSurface ? Color.black.opacity(0.14) : Color.white.opacity(0.18))
            .frame(width: 0.5, height: 12)
    }

    private func nonMusicSubtitle(for track: Track?) -> String {
        if track?.isPodcastEpisode == true {
            return L10n.Overlay.podcastStatus
        }
        if track?.isAdvertisement == true {
            return L10n.Overlay.advertisementStatus
        }
        return L10n.Overlay.nonMusicStatus
    }
}
