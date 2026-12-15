import AppKit
import LyriftCore
import SwiftUI

/// Non-activating borderless floating panel that stays above regular and fullscreen apps.
/// Remains non-focus-stealing when locked or temporarily Option-held; becomes key only when
/// explicitly unlocked so shortcuts like Cmd+, / Cmd++ / Cmd+- work naturally.
final class FloatingLyricsPanel: NSPanel {
    var allowsKeyStatus = false

    override var canBecomeKey: Bool { allowsKeyStatus }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        animationBehavior = .none
    }
}

/// Pure, testable state machine gating temporary `⌥ Option` interactive mode.
///
/// Prevents accidental popups during everyday `⌥` shortcuts (`⌥+←`, `⌥+Space`, `⌥+⌘+...`, typing accents)
/// or when Spotify is closed/stopped, while remaining instantaneous when hovering over the lyrics pill.
struct OptionInteractionGate: Equatable {
    let holdThreshold: TimeInterval
    let proximityPadding: CGFloat

    private(set) var optionHeldSince: Date?
    private(set) var isActive: Bool = false

    init(holdThreshold: TimeInterval = 0.30, proximityPadding: CGFloat = 24) {
        self.holdThreshold = holdThreshold
        self.proximityPadding = proximityPadding
    }

    /// Requires pure `.option` with no `.command`, `.control`, or `.shift` modifiers held.
    static func isPureOptionPressed(_ flags: NSEvent.ModifierFlags) -> Bool {
        let relevant: NSEvent.ModifierFlags = [.option, .command, .control, .shift]
        return flags.intersection(relevant) == .option
    }

    mutating func reset() {
        optionHeldSince = nil
        isActive = false
    }

    @discardableResult
    mutating func evaluate(
        flags: NSEvent.ModifierFlags,
        mouseLocation: NSPoint,
        pillScreenFrame: NSRect,
        panelScreenFrame: NSRect,
        baseOverlayVisible: Bool,
        isClickThroughLocked: Bool,
        isPointerPressed: Bool = false,
        now: Date = Date()
    ) -> Bool {
        guard baseOverlayVisible,
              isClickThroughLocked,
              Self.isPureOptionPressed(flags)
        else {
            reset()
            return false
        }

        if optionHeldSince == nil {
            optionHeldSince = now
        }

        let paddedPill = pillScreenFrame.insetBy(dx: -proximityPadding, dy: -proximityPadding)
        let paddedPanel = panelScreenFrame.insetBy(dx: -proximityPadding, dy: -proximityPadding)
        let isNearPill = paddedPill.contains(mouseLocation)
        let isInPanel = paddedPanel.contains(mouseLocation)

        if isActive {
            if isInPanel || isPointerPressed {
                return true
            }
            isActive = false
            return false
        }

        // Trigger 1: Immediate activation when pure ⌥ is pressed while pointer is inside/near the lyrics pill.
        if isNearPill {
            isActive = true
            return true
        }

        // Trigger 2: Pure ⌥ held continuously for >= 300ms while pointer moves into the panel bounds.
        if let heldSince = optionHeldSince,
           now.timeIntervalSince(heldSince) >= holdThreshold,
           isInPanel
        {
            isActive = true
            return true
        }

        return false
    }
}

@MainActor
final class FloatingLyricsPanelController {
    private static let centerXKey = "com.lyrift.app.panel.centerX.v2"
    private static let bottomYKey = "com.lyrift.app.panel.bottomY.v2"
    private static let legacyOriginXKey = "com.lyrift.app.panel.originX"
    private static let legacyOriginYKey = "com.lyrift.app.panel.originY"
    private static let positionSaveDebounceNanoseconds: UInt64 = 250_000_000
    private static let optionPollInterval: TimeInterval = 0.08

    private let model: AppModel
    private let userDefaults: UserDefaults
    private let panel: FloatingLyricsPanel
    private let hostingView: NSHostingView<FloatingLyricsView>

    /// Canonical anchor stored as (horizontal center, bottom edge) so font, weight, size,
    /// and width changes expand symmetrically in place with zero drift.
    private var anchorCenterX: CGFloat = 0
    private var anchorBottomY: CGFloat = 0
    private var isUpdatingFrameProgrammatically = false
    private var measuredPillRectInPanel: CGRect?

    private var optionGate = OptionInteractionGate()
    private var optionVerificationTimer: Timer?

    private var pendingPositionSaveTask: Task<Void, Never>?
    private var hasPendingPositionSave = false

    private var moveObserver: NSObjectProtocol?
    private var screenChangeObserver: NSObjectProtocol?
    private var appResignObserver: NSObjectProtocol?
    private var workspaceActivateObserver: NSObjectProtocol?
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var localMouseExitMonitor: Any?

    init(model: AppModel, userDefaults: UserDefaults = .standard) {
        self.model = model
        self.userDefaults = userDefaults

        let initialSize = Self.panelSize(for: model.settings, isInteractive: model.isInteractiveMode)
        let initialRect = NSRect(origin: .zero, size: initialSize)
        self.panel = FloatingLyricsPanel(contentRect: initialRect)

        // Create hostingView with an initially empty callback, then wire weak self below.
        self.hostingView = NSHostingView(rootView: FloatingLyricsView(model: model))
        // Critical: prevent SwiftUI intrinsic size changes (font, weight, lyric length) from
        // automatically resizing or shifting the NSPanel frame.
        self.hostingView.sizingOptions = []
        self.hostingView.autoresizingMask = [.width, .height]
        self.hostingView.wantsLayer = true
        self.hostingView.layer?.backgroundColor = NSColor.clear.cgColor

        panel.contentView = hostingView
        hostingView.rootView = FloatingLyricsView(model: model) { [weak self] pillRect in
            self?.measuredPillRectInPanel = pillRect
        }

        restoreOrCenterPosition()
        applyWindowSettings()
        installObservers()
        updateVisibility()
    }

    func tearDown() {
        flushPendingPositionSave()
        stopOptionVerificationTimer()
        optionGate.reset()

        if let moveObserver {
            NotificationCenter.default.removeObserver(moveObserver)
            self.moveObserver = nil
        }
        if let screenChangeObserver {
            NotificationCenter.default.removeObserver(screenChangeObserver)
            self.screenChangeObserver = nil
        }
        if let appResignObserver {
            NotificationCenter.default.removeObserver(appResignObserver)
            self.appResignObserver = nil
        }
        if let workspaceActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceActivateObserver)
            self.workspaceActivateObserver = nil
        }
        if let globalFlagsMonitor {
            NSEvent.removeMonitor(globalFlagsMonitor)
            self.globalFlagsMonitor = nil
        }
        if let localFlagsMonitor {
            NSEvent.removeMonitor(localFlagsMonitor)
            self.localFlagsMonitor = nil
        }
        if let localMouseExitMonitor {
            NSEvent.removeMonitor(localMouseExitMonitor)
            self.localMouseExitMonitor = nil
        }
        panel.orderOut(nil)
    }

    func applyWindowSettings() {
        let settings = model.settings

        let targetLevel: NSWindow.Level = settings.showOverFullscreen ? .statusBar : .floating
        if panel.level != targetLevel {
            panel.level = targetLevel
        }

        let targetBehavior: NSWindow.CollectionBehavior = settings.showOverFullscreen
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            : [.canJoinAllSpaces, .ignoresCycle]
        if panel.collectionBehavior != targetBehavior {
            panel.collectionBehavior = targetBehavior
        }

        if !settings.isClickThroughLocked || !model.isBaseOverlayVisible {
            resetOptionGate()
        }

        applyAnchoredFrame(
            size: Self.panelSize(for: settings, isInteractive: model.isInteractiveMode),
            display: true
        )
        updateClickThrough()
        updateVisibility()
    }

    func updateClickThrough() {
        if !model.settings.isClickThroughLocked || !model.isBaseOverlayVisible {
            resetOptionGate()
        }
        let interactive = model.isInteractiveMode
        applyAnchoredFrame(
            size: Self.panelSize(for: model.settings, isInteractive: interactive),
            display: true
        )
        panel.ignoresMouseEvents = !interactive
        panel.allowsKeyStatus = !model.settings.isClickThroughLocked
        panel.invalidateCursorRects(for: hostingView)
        updateVisibility()
    }

    func updateVisibility() {
        if model.shouldDisplayOverlay {
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
        } else {
            resetOptionGate()
            if panel.isVisible {
                panel.orderOut(nil)
            }
        }
    }

    func resetToDefaultPosition() {
        pendingPositionSaveTask?.cancel()
        pendingPositionSaveTask = nil
        hasPendingPositionSave = false

        userDefaults.removeObject(forKey: Self.centerXKey)
        userDefaults.removeObject(forKey: Self.bottomYKey)
        userDefaults.removeObject(forKey: Self.legacyOriginXKey)
        userDefaults.removeObject(forKey: Self.legacyOriginYKey)
        centerNearBottomOfMainScreen()
    }

    // MARK: - Sizing & Clamping

    static func panelSize(for settings: AppSettings, isInteractive: Bool) -> NSSize {
        let horizontalPadding = FloatingLyricsView.panelHorizontalPadding * 2
        let width = CGFloat(settings.maxOverlayWidth) + horizontalPadding
        let fontSize = CGFloat(settings.fontSize)
        let primaryHeight = fontSize * 2.35
        let hasSecondary = settings.displayMode == .dualLine || settings.showTranslation
        let secondaryHeight: CGFloat = hasSecondary ? (max(12, fontSize * 0.62) * 1.45 + 5) : 0
        let pillPadding: CGFloat = settings.backdropStyle == .frostedPill ? 24 : 20
        let outerPadding = FloatingLyricsView.panelTopPadding + FloatingLyricsView.panelBottomPadding
        let controlBarAllowance: CGFloat = isInteractive ? FloatingLyricsView.controlBarAllowance : 0
        let minHeight: CGFloat = isInteractive ? 136 : 94
        let height = ceil(max(minHeight, primaryHeight + secondaryHeight + pillPadding + outerPadding + controlBarAllowance))
        return NSSize(width: width, height: height)
    }

    static func clampedAnchor(
        centerX: CGFloat,
        bottomY: CGFloat,
        panelHeight: CGFloat,
        bounds: NSRect
    ) -> (centerX: CGFloat, bottomY: CGFloat) {
        let horizontalPadding: CGFloat = 80
        let clampedX = min(max(centerX, bounds.minX + horizontalPadding), bounds.maxX - horizontalPadding)
        let minBottomY = bounds.minY - 12
        let maxBottomY = max(minBottomY, bounds.maxY - panelHeight - 8)
        let clampedY = min(max(bottomY, minBottomY), maxBottomY)
        return (clampedX, clampedY)
    }

    private func restoreOrCenterPosition() {
        if userDefaults.object(forKey: Self.centerXKey) != nil,
           userDefaults.object(forKey: Self.bottomYKey) != nil
        {
            anchorCenterX = CGFloat(userDefaults.double(forKey: Self.centerXKey))
            anchorBottomY = CGFloat(userDefaults.double(forKey: Self.bottomYKey))
            applyAnchoredFrame(
                size: Self.panelSize(for: model.settings, isInteractive: model.isInteractiveMode),
                display: false
            )
        } else {
            // Migrate cleanly to centered bottom default (avoids carrying over previously drifted v1 origin).
            userDefaults.removeObject(forKey: Self.legacyOriginXKey)
            userDefaults.removeObject(forKey: Self.legacyOriginYKey)
            centerNearBottomOfMainScreen()
        }
    }

    private func centerNearBottomOfMainScreen() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        anchorCenterX = visible.midX
        anchorBottomY = visible.minY + 12
        applyAnchoredFrame(
            size: Self.panelSize(for: model.settings, isInteractive: model.isInteractiveMode),
            display: true
        )
    }

    private func applyAnchoredFrame(size: NSSize, display: Bool) {
        // Reserve full interactive height when clamping so the interactiveControlBar never clips
        // behind the macOS menu bar or notch when toggled near the top edge of a screen.
        let interactiveHeight = Self.panelSize(for: model.settings, isInteractive: true).height
        let clamped = clampedAnchorOnAvailableScreens(
            centerX: anchorCenterX,
            bottomY: anchorBottomY,
            panelHeight: max(size.height, interactiveHeight)
        )
        anchorCenterX = clamped.centerX
        anchorBottomY = clamped.bottomY

        let targetFrame = NSRect(
            x: (anchorCenterX - size.width / 2).rounded(),
            y: anchorBottomY.rounded(),
            width: size.width.rounded(),
            height: size.height.rounded()
        )

        guard abs(panel.frame.origin.x - targetFrame.origin.x) > 0.5
            || abs(panel.frame.origin.y - targetFrame.origin.y) > 0.5
            || abs(panel.frame.width - targetFrame.width) > 0.5
            || abs(panel.frame.height - targetFrame.height) > 0.5
        else {
            return
        }

        isUpdatingFrameProgrammatically = true
        panel.setFrame(targetFrame, display: display)
        isUpdatingFrameProgrammatically = false
    }

    private func clampedAnchorOnAvailableScreens(
        centerX: CGFloat,
        bottomY: CGFloat,
        panelHeight: CGFloat
    ) -> (centerX: CGFloat, bottomY: CGFloat) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return (centerX, bottomY) }

        let probe = NSPoint(x: centerX, y: bottomY + 40)
        let targetScreen = screens.first(where: { $0.frame.contains(probe) }) ?? NSScreen.main ?? screens[0]
        return Self.clampedAnchor(
            centerX: centerX,
            bottomY: bottomY,
            panelHeight: panelHeight,
            bounds: targetScreen.visibleFrame
        )
    }

    // MARK: - Debounced Position Persistence

    private func scheduleDebouncedPositionSave() {
        hasPendingPositionSave = true
        pendingPositionSaveTask?.cancel()
        pendingPositionSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.positionSaveDebounceNanoseconds)
            guard !Task.isCancelled else { return }
            self?.flushPendingPositionSave()
        }
    }

    private func flushPendingPositionSave() {
        pendingPositionSaveTask?.cancel()
        pendingPositionSaveTask = nil
        guard hasPendingPositionSave else { return }
        hasPendingPositionSave = false
        userDefaults.set(Double(anchorCenterX), forKey: Self.centerXKey)
        userDefaults.set(Double(anchorBottomY), forKey: Self.bottomYKey)
    }

    // MARK: - Option Interaction Gating & Secure Input Safety

    private func currentPillScreenFrame() -> NSRect {
        let panelFrame = panel.frame
        if let localRect = measuredPillRectInPanel,
           localRect.width > 10,
           localRect.height > 10
        {
            // SwiftUI coordinate space origin is top-left; AppKit screen coordinates are bottom-left.
            return NSRect(
                x: panelFrame.minX + localRect.minX,
                y: panelFrame.maxY - localRect.maxY,
                width: localRect.width,
                height: localRect.height
            )
        }
        // Fallback: tight lower pill portion of the panel frame (matches FloatingLyricsView outer shadow padding).
        let horizontalInset = FloatingLyricsView.panelHorizontalPadding
        let bottomInset = FloatingLyricsView.panelBottomPadding
        let topInset = FloatingLyricsView.panelTopPadding
        let controlReserve: CGFloat = model.isInteractiveMode ? FloatingLyricsView.controlBarAllowance : 0
        return NSRect(
            x: panelFrame.minX + horizontalInset,
            y: panelFrame.minY + bottomInset,
            width: max(40, panelFrame.width - horizontalInset * 2),
            height: max(40, panelFrame.height - controlReserve - bottomInset - topInset)
        )
    }

    private var hasActiveOptionTracking: Bool {
        optionGate.optionHeldSince != nil
            || optionGate.isActive
            || model.isOptionKeyPressed
            || optionVerificationTimer != nil
    }

    private func handleModifierFlagsUpdate(_ flags: NSEvent.ModifierFlags) {
        guard model.isBaseOverlayVisible, model.settings.isClickThroughLocked else {
            if hasActiveOptionTracking {
                resetOptionGate()
            }
            return
        }

        // Fast-path: ignore everyday non-Option modifier keypresses (Shift/Cmd/Ctrl/CapsLock)
        // when Option tracking is already idle.
        if !OptionInteractionGate.isPureOptionPressed(flags) && !hasActiveOptionTracking {
            return
        }

        let isActive = optionGate.evaluate(
            flags: flags,
            mouseLocation: NSEvent.mouseLocation,
            pillScreenFrame: currentPillScreenFrame(),
            panelScreenFrame: panel.frame,
            baseOverlayVisible: model.isBaseOverlayVisible,
            isClickThroughLocked: model.settings.isClickThroughLocked,
            isPointerPressed: NSEvent.pressedMouseButtons != 0
        )

        if model.isOptionKeyPressed != isActive {
            model.isOptionKeyPressed = isActive
        }

        // Poll modifier flags & cursor ONLY while pure Option is actively held or interactive mode is active.
        // Costs 0 CPU/wakeups at idle and guarantees Secure Input fields can never leave Option stuck true.
        if optionGate.optionHeldSince != nil || model.isOptionKeyPressed {
            startOptionVerificationTimer()
        } else {
            stopOptionVerificationTimer()
        }
    }

    private func verifyLiveOptionState() {
        guard hasActiveOptionTracking else { return }
        handleModifierFlagsUpdate(NSEvent.modifierFlags)
    }

    private func resetOptionGate() {
        optionGate.reset()
        stopOptionVerificationTimer()
        if model.isOptionKeyPressed {
            model.isOptionKeyPressed = false
        }
    }

    private func startOptionVerificationTimer() {
        guard optionVerificationTimer == nil else { return }
        let timer = Timer(timeInterval: Self.optionPollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.verifyLiveOptionState()
            }
        }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        optionVerificationTimer = timer
    }

    private func stopOptionVerificationTimer() {
        optionVerificationTimer?.invalidate()
        optionVerificationTimer = nil
    }

    private func installObservers() {
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isUpdatingFrameProgrammatically else { return }
                let frame = self.panel.frame
                self.anchorCenterX = frame.midX
                self.anchorBottomY = frame.minY
                self.scheduleDebouncedPositionSave()
            }
        }

        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.applyAnchoredFrame(
                    size: Self.panelSize(for: self.model.settings, isInteractive: self.model.isInteractiveMode),
                    display: true
                )
            }
        }

        appResignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.verifyLiveOptionState()
            }
        }

        workspaceActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.verifyLiveOptionState()
            }
        }

        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let flags = event.modifierFlags
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleModifierFlagsUpdate(flags)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleModifierFlagsUpdate(flags)
                }
            }
        }

        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let flags = event.modifierFlags
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleModifierFlagsUpdate(flags)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleModifierFlagsUpdate(flags)
                }
            }
            return event
        }

        localMouseExitMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseExited) { [weak self] event in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.verifyLiveOptionState()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.verifyLiveOptionState()
                }
            }
            return event
        }
    }
}
