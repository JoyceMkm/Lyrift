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

@MainActor
final class FloatingLyricsPanelController {
    private static let centerXKey = "com.lyrift.app.panel.centerX.v2"
    private static let bottomYKey = "com.lyrift.app.panel.bottomY.v2"
    private static let legacyOriginXKey = "com.lyrift.app.panel.originX"
    private static let legacyOriginYKey = "com.lyrift.app.panel.originY"

    private let model: AppModel
    private let panel: FloatingLyricsPanel
    private let hostingView: NSHostingView<FloatingLyricsView>

    /// Canonical anchor stored as (horizontal center, bottom edge) so font, weight, size,
    /// and width changes expand symmetrically in place with zero drift.
    private var anchorCenterX: CGFloat = 0
    private var anchorBottomY: CGFloat = 0
    private var isUpdatingFrameProgrammatically = false

    private var moveObserver: NSObjectProtocol?
    private var screenChangeObserver: NSObjectProtocol?
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?

    init(model: AppModel) {
        self.model = model
        let initialSize = Self.panelSize(for: model.settings)
        let initialRect = NSRect(origin: .zero, size: initialSize)

        self.panel = FloatingLyricsPanel(contentRect: initialRect)
        self.hostingView = NSHostingView(rootView: FloatingLyricsView(model: model))
        // Critical: prevent SwiftUI intrinsic size changes (font, weight, lyric length) from
        // automatically resizing or shifting the NSPanel frame.
        self.hostingView.sizingOptions = []
        self.hostingView.autoresizingMask = [.width, .height]
        self.hostingView.wantsLayer = true
        self.hostingView.layer?.backgroundColor = NSColor.clear.cgColor

        panel.contentView = hostingView

        restoreOrCenterPosition()
        applyWindowSettings()
        installObservers()
        updateVisibility()
    }

    func tearDown() {
        if let moveObserver {
            NotificationCenter.default.removeObserver(moveObserver)
            self.moveObserver = nil
        }
        if let screenChangeObserver {
            NotificationCenter.default.removeObserver(screenChangeObserver)
            self.screenChangeObserver = nil
        }
        if let globalFlagsMonitor {
            NSEvent.removeMonitor(globalFlagsMonitor)
            self.globalFlagsMonitor = nil
        }
        if let localFlagsMonitor {
            NSEvent.removeMonitor(localFlagsMonitor)
            self.localFlagsMonitor = nil
        }
        panel.orderOut(nil)
    }

    func applyWindowSettings() {
        let settings = model.settings

        panel.level = settings.showOverFullscreen ? .statusBar : .floating
        panel.collectionBehavior = settings.showOverFullscreen
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            : [.canJoinAllSpaces, .ignoresCycle]

        applyAnchoredFrame(size: Self.panelSize(for: settings), display: true)
        updateClickThrough()
        updateVisibility()
    }

    func updateClickThrough() {
        let interactive = model.isInteractiveMode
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
            if panel.isVisible {
                panel.orderOut(nil)
            }
        }
    }

    func resetToDefaultPosition() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Self.centerXKey)
        defaults.removeObject(forKey: Self.bottomYKey)
        defaults.removeObject(forKey: Self.legacyOriginXKey)
        defaults.removeObject(forKey: Self.legacyOriginYKey)
        centerNearBottomOfMainScreen()
    }

    private static func panelSize(for settings: AppSettings) -> NSSize {
        let width = CGFloat(settings.maxOverlayWidth) + 32
        let height = max(210, CGFloat(settings.fontSize) * 4.4 + 98)
        return NSSize(width: width, height: height)
    }

    private func restoreOrCenterPosition() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.centerXKey) != nil,
           defaults.object(forKey: Self.bottomYKey) != nil
        {
            anchorCenterX = CGFloat(defaults.double(forKey: Self.centerXKey))
            anchorBottomY = CGFloat(defaults.double(forKey: Self.bottomYKey))
            applyAnchoredFrame(size: Self.panelSize(for: model.settings), display: false)
        } else {
            // Migrate cleanly to centered bottom default (avoids carrying over previously drifted v1 origin).
            defaults.removeObject(forKey: Self.legacyOriginXKey)
            defaults.removeObject(forKey: Self.legacyOriginYKey)
            centerNearBottomOfMainScreen()
        }
    }

    private func centerNearBottomOfMainScreen() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        anchorCenterX = visible.midX
        anchorBottomY = visible.minY + 24
        applyAnchoredFrame(size: Self.panelSize(for: model.settings), display: true)
    }

    private func applyAnchoredFrame(size: NSSize, display: Bool) {
        let clamped = clampedAnchor(centerX: anchorCenterX, bottomY: anchorBottomY)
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

    private func clampedAnchor(centerX: CGFloat, bottomY: CGFloat) -> (centerX: CGFloat, bottomY: CGFloat) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return (centerX, bottomY) }

        let probe = NSPoint(x: centerX, y: bottomY + 40)
        let targetScreen = screens.first(where: { $0.frame.contains(probe) }) ?? NSScreen.main ?? screens[0]
        let bounds = targetScreen.visibleFrame

        // Symmetric clamping around centerX so resizing never introduces directional bias.
        let horizontalPadding: CGFloat = 80
        let clampedX = min(max(centerX, bounds.minX + horizontalPadding), bounds.maxX - horizontalPadding)
        let clampedY = min(max(bottomY, bounds.minY - 12), bounds.maxY - 90)
        return (clampedX, clampedY)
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
                UserDefaults.standard.set(Double(self.anchorCenterX), forKey: Self.centerXKey)
                UserDefaults.standard.set(Double(self.anchorBottomY), forKey: Self.bottomYKey)
            }
        }

        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.applyAnchoredFrame(size: Self.panelSize(for: self.model.settings), display: true)
            }
        }

        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let optionDown = event.modifierFlags.contains(.option)
            Task { @MainActor [weak self] in
                self?.model.isOptionKeyPressed = optionDown
            }
        }

        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let optionDown = event.modifierFlags.contains(.option)
            Task { @MainActor [weak self] in
                self?.model.isOptionKeyPressed = optionDown
            }
            return event
        }
    }
}
