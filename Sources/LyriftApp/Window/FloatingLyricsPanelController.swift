import AppKit
import CoreGraphics
import LyriftCore
import OSLog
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

        // Force Dark Aqua by default so `.hudWindow` / `.popover` frosted glass never turns milky-white
        // behind white lyrics in macOS Light Mode; switched explicitly via `setLightAppearance(_:)`.
        appearance = NSAppearance(named: .darkAqua)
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

/// Normalized anchor position within a display's `visibleFrame`, invariant to display scaling changes
/// and safe across external display connect/disconnect cycles.
struct ScreenRelativeAnchor: Codable, Equatable, Sendable {
    /// Horizontal center fraction in `[0, 1]` across `visibleFrame.width` (`0.5` = centered).
    var relativeCenterX: Double
    /// Bottom edge fraction in `[0, 1]` across `visibleFrame.height`.
    var relativeBottomY: Double

    static let defaultBottomCenter = ScreenRelativeAnchor(relativeCenterX: 0.5, relativeBottomY: 0.015)

    init(relativeCenterX: Double, relativeBottomY: Double) {
        self.relativeCenterX = Self.clampUnit(relativeCenterX, fallback: 0.5)
        self.relativeBottomY = Self.clampUnit(relativeBottomY, fallback: 0.015)
    }

    private static func clampUnit(_ value: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(1.0, max(0.0, value))
    }

    static func fromAbsolute(centerX: CGFloat, bottomY: CGFloat, in visibleFrame: NSRect) -> ScreenRelativeAnchor {
        let width = max(1, visibleFrame.width)
        let height = max(1, visibleFrame.height)
        return ScreenRelativeAnchor(
            relativeCenterX: Double((centerX - visibleFrame.minX) / width),
            relativeBottomY: Double((bottomY - visibleFrame.minY) / height)
        )
    }

    func absoluteAnchor(in visibleFrame: NSRect) -> (centerX: CGFloat, bottomY: CGFloat) {
        let centerX = visibleFrame.minX + CGFloat(relativeCenterX) * visibleFrame.width
        let bottomY = visibleFrame.minY + CGFloat(relativeBottomY) * visibleFrame.height
        return (centerX, bottomY)
    }
}

/// Pure display geometry descriptor decoupled from live `NSScreen` instances for deterministic testing.
struct DisplayDescriptor: Equatable, Sendable {
    let id: String
    let frame: NSRect
    let visibleFrame: NSRect
}

/// Per-display normalized anchor store paired with per-topology active display tracking.
/// Disconnecting an external monitor switches cleanly to the remaining display without overwriting
/// the unplugged display's saved anchor, and replugging restores the exact saved position.
struct DisplayAnchorStore: Equatable, Sendable {
    private static let logger = Logger(subsystem: "com.lyrift.app", category: "FloatingLyricsPanel")
    static let anchorsDefaultsKey = "com.lyrift.app.panel.displayAnchors.v3"
    static let topologyDefaultsKey = "com.lyrift.app.panel.topologyActiveDisplay.v3"

    var anchorsByDisplay: [String: ScreenRelativeAnchor]
    var activeDisplayByTopology: [String: String]

    init(
        anchorsByDisplay: [String: ScreenRelativeAnchor] = [:],
        activeDisplayByTopology: [String: String] = [:]
    ) {
        self.anchorsByDisplay = anchorsByDisplay
        self.activeDisplayByTopology = activeDisplayByTopology
    }

    var isEmpty: Bool {
        anchorsByDisplay.isEmpty && activeDisplayByTopology.isEmpty
    }

    static func topologyKey(for displayIdentifiers: [String]) -> String {
        displayIdentifiers.sorted().joined(separator: "|")
    }

    static func topologyKey(for displays: [DisplayDescriptor]) -> String {
        topologyKey(for: displays.map(\.id))
    }

    /// Resolves which display and normalized anchor should be active for the current display topology.
    /// Priority:
    /// 1. Previously active display saved for this exact topology (restores external display on replug).
    /// 2. Currently active display if still connected (preserves placement on resolution/Dock changes).
    /// 3. Main display's saved anchor, or centered bottom default (`relativeCenterX = 0.5`).
    func resolveTarget(
        for displays: [DisplayDescriptor],
        mainDisplayID: String?,
        currentDisplayID: String?
    ) -> (display: DisplayDescriptor, anchor: ScreenRelativeAnchor)? {
        guard !displays.isEmpty else { return nil }

        let topology = Self.topologyKey(for: displays)
        if let savedDisplayID = activeDisplayByTopology[topology],
           let savedDisplay = displays.first(where: { $0.id == savedDisplayID })
        {
            return (savedDisplay, anchorsByDisplay[savedDisplay.id] ?? .defaultBottomCenter)
        }

        if let currentDisplayID,
           let currentDisplay = displays.first(where: { $0.id == currentDisplayID })
        {
            return (currentDisplay, anchorsByDisplay[currentDisplay.id] ?? .defaultBottomCenter)
        }

        if let mainDisplayID,
           let mainDisplay = displays.first(where: { $0.id == mainDisplayID })
        {
            return (mainDisplay, anchorsByDisplay[mainDisplay.id] ?? .defaultBottomCenter)
        }

        let first = displays[0]
        return (first, anchorsByDisplay[first.id] ?? .defaultBottomCenter)
    }

    mutating func recordPlacement(
        displayID: String,
        anchor: ScreenRelativeAnchor,
        topology: String
    ) {
        anchorsByDisplay[displayID] = anchor
        activeDisplayByTopology[topology] = displayID
    }

    /// Selects the display that best matches a panel rect (center hit -> largest overlap -> nearest).
    static func bestMatchingDisplay(
        for panelRect: NSRect,
        in displays: [DisplayDescriptor]
    ) -> DisplayDescriptor? {
        guard !displays.isEmpty else { return nil }
        let center = NSPoint(x: panelRect.midX, y: panelRect.midY)
        if let containing = displays.first(where: { $0.frame.contains(center) }) {
            return containing
        }

        var bestOverlapDisplay: DisplayDescriptor?
        var bestOverlapArea: CGFloat = 0
        for display in displays {
            let overlap = display.frame.intersection(panelRect)
            if !overlap.isNull && !overlap.isEmpty {
                let area = overlap.width * overlap.height
                if area > bestOverlapArea {
                    bestOverlapArea = area
                    bestOverlapDisplay = display
                }
            }
        }
        if let bestOverlapDisplay {
            return bestOverlapDisplay
        }

        return displays.min { lhs, rhs in
            squaredDistance(from: center, to: lhs.frame) < squaredDistance(from: center, to: rhs.frame)
        }
    }

    private static func squaredDistance(from point: NSPoint, to rect: NSRect) -> CGFloat {
        let clampedX = min(max(point.x, rect.minX), rect.maxX)
        let clampedY = min(max(point.y, rect.minY), rect.maxY)
        let dx = point.x - clampedX
        let dy = point.y - clampedY
        return dx * dx + dy * dy
    }

    @discardableResult
    mutating func migrateLegacyV2(
        centerX: CGFloat,
        bottomY: CGFloat,
        displays: [DisplayDescriptor],
        mainDisplayID: String?,
        panelWidth: CGFloat,
        panelHeight: CGFloat
    ) -> (display: DisplayDescriptor, anchor: ScreenRelativeAnchor)? {
        guard !displays.isEmpty else { return nil }

        let probeRect = NSRect(
            x: centerX - max(1, panelWidth) / 2,
            y: bottomY,
            width: max(1, panelWidth),
            height: max(1, panelHeight)
        )
        let targetDisplay = Self.bestMatchingDisplay(for: probeRect, in: displays)
            ?? displays.first(where: { $0.id == mainDisplayID })
            ?? displays[0]

        let clamped = FloatingLyricsPanelController.clampedAnchor(
            centerX: centerX,
            bottomY: bottomY,
            panelWidth: panelWidth,
            panelHeight: panelHeight,
            bounds: targetDisplay.visibleFrame
        )
        let anchor = ScreenRelativeAnchor.fromAbsolute(
            centerX: clamped.centerX,
            bottomY: clamped.bottomY,
            in: targetDisplay.visibleFrame
        )
        recordPlacement(
            displayID: targetDisplay.id,
            anchor: anchor,
            topology: Self.topologyKey(for: displays)
        )
        return (targetDisplay, anchor)
    }

    static func load(from userDefaults: UserDefaults) -> DisplayAnchorStore {
        var anchors: [String: ScreenRelativeAnchor] = [:]
        var topology: [String: String] = [:]

        if let data = userDefaults.data(forKey: anchorsDefaultsKey) {
            do {
                anchors = try JSONDecoder().decode([String: ScreenRelativeAnchor].self, from: data)
            } catch {
                logger.error("Failed to decode per-display anchors: \(error.localizedDescription, privacy: .public)")
            }
        }

        if let data = userDefaults.data(forKey: topologyDefaultsKey) {
            do {
                topology = try JSONDecoder().decode([String: String].self, from: data)
            } catch {
                logger.error("Failed to decode display topology map: \(error.localizedDescription, privacy: .public)")
            }
        }

        return DisplayAnchorStore(anchorsByDisplay: anchors, activeDisplayByTopology: topology)
    }

    func save(to userDefaults: UserDefaults) {
        do {
            let anchorData = try JSONEncoder().encode(anchorsByDisplay)
            userDefaults.set(anchorData, forKey: Self.anchorsDefaultsKey)
            let topologyData = try JSONEncoder().encode(activeDisplayByTopology)
            userDefaults.set(topologyData, forKey: Self.topologyDefaultsKey)
        } catch {
            Self.logger.error("Failed to encode per-display anchors: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func clear(from userDefaults: UserDefaults) {
        userDefaults.removeObject(forKey: anchorsDefaultsKey)
        userDefaults.removeObject(forKey: topologyDefaultsKey)
    }
}

/// Pure, testable state machine gating temporary `⌥ Option` interactive mode.
///
/// Prevents accidental popups during everyday `⌥` shortcuts (`⌥+←`, `⌥+Space`, `⌥+⌘+...`, typing accents)
/// or when Spotify is closed/stopped, while remaining instantaneous when hovering over the lyrics pill
/// and allowing `⌥+⇧` once active so coarse `±0.5s` timing offset steps work smoothly in locked mode.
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

    /// Permits pure `.option` or `[.option, .shift]` (for coarse `±0.5s` offset clicks) while rejecting
    /// `.command`, `.control`, or release of `.option`.
    static func isOptionMaintained(_ flags: NSEvent.ModifierFlags) -> Bool {
        let relevant: NSEvent.ModifierFlags = [.option, .command, .control, .shift]
        let masked = flags.intersection(relevant)
        return masked == .option || masked == [.option, .shift]
    }

    /// Returns whether `flags` satisfy the modifier requirement for the given activation state.
    /// Activation from idle requires pure `.option`; maintaining an active session also allows `⌥+⇧`.
    static func allowsModifiers(_ flags: NSEvent.ModifierFlags, whileActive isActive: Bool) -> Bool {
        isActive ? isOptionMaintained(flags) : isPureOptionPressed(flags)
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
              Self.allowsModifiers(flags, whileActive: isActive)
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
            if !Self.isPureOptionPressed(flags) {
                optionHeldSince = nil
            }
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

    /// Generous outer shadow clearance minimums (`H: 32, T: 20, B: 34`) so `FloatingSurfaceShadow`
    /// never clips against the `NSPanel` frame on light wallpapers.
    nonisolated static let shadowClearanceHorizontal: CGFloat = 32
    nonisolated static let shadowClearanceTop: CGFloat = 20
    nonisolated static let shadowClearanceBottom: CGFloat = 34

    /// Magnetic horizontal center snap radius in points during user drag (bypassed while `⌘` is held).
    nonisolated static let magneticCenterSnapThreshold: CGFloat = 10

    /// Outset applied around the measured lyrics pill rect for Smart Cursor Dodge hit-testing.
    nonisolated static let cursorDodgeOutset: CGFloat = 14

    private struct PendingPositionSave {
        let displayID: String
        let anchor: ScreenRelativeAnchor
        let topology: String
    }

    /// Fired strictly on enter/exit boolean transitions when Smart Cursor Dodge triggers while locked.
    var onCursorHoverDodgeChanged: ((Bool) -> Void)?

    /// Enables Smart Cursor Dodge ("Auto-Fade Near Mouse") while locked and visible.
    var isCursorDodgeEnabled: Bool = false {
        didSet {
            guard oldValue != isCursorDodgeEnabled else { return }
            updateCursorDodgeMonitoring()
        }
    }

    /// Read-only current Smart Cursor Dodge state.
    private(set) var isCursorDodging: Bool = false

    /// Read-only indicator of whether the panel currently uses Light Aqua appearance.
    var isLightAppearance: Bool {
        panel.appearance?.name == .aqua
    }

    /// Exposed internally for deterministic lifecycle verification in unit tests.
    internal var isCursorDodgeMonitorActive: Bool {
        globalCursorDodgeMonitor != nil || localCursorDodgeMonitor != nil
    }

    private let model: AppModel
    private let userDefaults: UserDefaults
    private let panel: FloatingLyricsPanel
    private let hostingView: NSHostingView<FloatingLyricsView>

    /// Canonical anchor stored as (horizontal center, bottom edge) so font, weight, size,
    /// and width changes expand symmetrically in place with zero drift.
    private var anchorCenterX: CGFloat = 0
    private var anchorBottomY: CGFloat = 0
    private var activeDisplayID: String?
    private var anchorStore: DisplayAnchorStore
    private var isUpdatingFrameProgrammatically = false
    private var isMagneticallySnapped = false
    private var measuredPillRectInPanel: CGRect?

    private var optionGate = OptionInteractionGate()
    private var optionVerificationTimer: Timer?

    private var pendingPositionSaveTask: Task<Void, Never>?
    private var pendingPositionSave: PendingPositionSave?
    private var hasPendingPositionSave = false

    private var moveObserver: NSObjectProtocol?
    private var screenChangeObserver: NSObjectProtocol?
    private var appResignObserver: NSObjectProtocol?
    private var workspaceActivateObserver: NSObjectProtocol?
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var localMouseExitMonitor: Any?
    private var globalCursorDodgeMonitor: Any?
    private var localCursorDodgeMonitor: Any?

    init(model: AppModel, userDefaults: UserDefaults = .standard) {
        self.model = model
        self.userDefaults = userDefaults
        self.anchorStore = DisplayAnchorStore.load(from: userDefaults)

        // Always keep the NSPanel sized at constant interactive height (+ shadow clearance) so
        // toggling `⌥` never causes synchronous WindowServer `setFrame` resizes or chops animations.
        let initialSize = Self.constantPanelSize(for: model.settings)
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
            self?.updateMeasuredPillFrame(pillRect)
        }

        restoreOrCenterPosition()
        applyWindowSettings()
        installObservers()
        updateVisibility()
    }

    func tearDown() {
        flushPendingPositionSave()
        stopOptionVerificationTimer()
        uninstallCursorDodgeMonitor()
        setCursorDodging(false)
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

    /// Switches the panel's AppKit appearance between Light Frosted (`.aqua`) and Dark HUD (`.darkAqua`).
    func setLightAppearance(_ isLight: Bool) {
        let targetName: NSAppearance.Name = isLight ? .aqua : .darkAqua
        if panel.appearance?.name != targetName {
            panel.appearance = NSAppearance(named: targetName)
        }
    }

    /// Records the SwiftUI-measured lyrics pill rect inside the panel's coordinate space.
    func updateMeasuredPillFrame(_ rect: CGRect) {
        measuredPillRectInPanel = rect
        if isCursorDodgeMonitorActive {
            evaluateCursorDodge(mouseLocation: NSEvent.mouseLocation)
        }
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

        isCursorDodgeEnabled = settings.fadeOnMouseHover
        setLightAppearance(FloatingLyricsView.isLightGlassSurface(for: settings))

        applyAnchoredFrame(
            size: Self.constantPanelSize(for: settings),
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
        // Constant interactive panel size means toggling `⌥` performs zero synchronous frame resizes.
        applyAnchoredFrame(
            size: Self.constantPanelSize(for: model.settings),
            display: true
        )
        panel.ignoresMouseEvents = !interactive
        panel.allowsKeyStatus = !model.settings.isClickThroughLocked
        panel.invalidateCursorRects(for: hostingView)
        if interactive {
            setCursorDodging(false)
        }
        updateVisibility()
        updateCursorDodgeMonitoring()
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
        updateCursorDodgeMonitoring()
    }

    func resetToDefaultPosition() {
        pendingPositionSaveTask?.cancel()
        pendingPositionSaveTask = nil
        pendingPositionSave = nil
        hasPendingPositionSave = false
        isMagneticallySnapped = false

        anchorStore = DisplayAnchorStore()
        DisplayAnchorStore.clear(from: userDefaults)
        userDefaults.removeObject(forKey: Self.centerXKey)
        userDefaults.removeObject(forKey: Self.bottomYKey)
        userDefaults.removeObject(forKey: Self.legacyOriginXKey)
        userDefaults.removeObject(forKey: Self.legacyOriginYKey)
        centerNearBottomOfMainScreen()
    }

    // MARK: - Sizing, Clamping & Magnetic Snap

    static func primaryHeightMultiplier(for fontSize: CGFloat) -> CGFloat {
        // Keep compact/default heights tight while giving 45–60pt CJK 2-line wrap full 2.75x clearance.
        let lowFont: CGFloat = 28
        let highFont: CGFloat = 40
        let lowMultiplier: CGFloat = 2.45
        let highMultiplier: CGFloat = 2.75
        if fontSize <= lowFont { return lowMultiplier }
        if fontSize >= highFont { return highMultiplier }
        let progress = (fontSize - lowFont) / (highFont - lowFont)
        return lowMultiplier + progress * (highMultiplier - lowMultiplier)
    }

    static func panelSize(for settings: AppSettings, isInteractive: Bool) -> NSSize {
        let horizontalPadding = max(FloatingLyricsView.panelHorizontalPadding, shadowClearanceHorizontal) * 2
        let width = CGFloat(settings.maxOverlayWidth) + horizontalPadding
        let fontSize = CGFloat(settings.fontSize)
        let primaryHeight = fontSize * primaryHeightMultiplier(for: fontSize)
        let hasSecondary = settings.displayMode == .dualLine || settings.showTranslation
        let secondaryFontSize = max(12, fontSize * 0.62)
        // Reserve compact secondary space even in single-line mode so fetch-error / drag hints never clip.
        let secondaryHeight: CGFloat = hasSecondary
            ? (secondaryFontSize * 1.45 + 5)
            : (secondaryFontSize * 1.15 + 4)
        let romanizationHeight: CGFloat = settings.showRomanization
            ? (max(11, fontSize * 0.46) * 1.35 + 4)
            : 0
        let pillPadding: CGFloat = settings.backdropStyle == .frostedPill ? 24 : 20
        let outerPadding = FloatingLyricsView.panelTopPadding + FloatingLyricsView.panelBottomPadding
        let controlBarAllowance: CGFloat = isInteractive ? FloatingLyricsView.controlBarAllowance : 0
        let minHeight: CGFloat = isInteractive ? 136 : 94
        let height = ceil(max(minHeight, primaryHeight + secondaryHeight + romanizationHeight + pillPadding + outerPadding + controlBarAllowance))
        return NSSize(width: width, height: height)
    }

    /// Constant live `NSPanel` size: always reserves `interactiveControlBar` height and generous
    /// `H: 32, T: 20, B: 34` shadow clearance regardless of lock state.
    static func constantPanelSize(for settings: AppSettings) -> NSSize {
        let interactive = panelSize(for: settings, isInteractive: true)
        let extraTop = max(0, shadowClearanceTop - FloatingLyricsView.panelTopPadding)
        let extraBottom = max(0, shadowClearanceBottom - FloatingLyricsView.panelBottomPadding)
        return NSSize(width: interactive.width, height: interactive.height + extraTop + extraBottom)
    }

    nonisolated static func clampedAnchor(
        centerX: CGFloat,
        bottomY: CGFloat,
        panelHeight: CGFloat,
        bounds: NSRect
    ) -> (centerX: CGFloat, bottomY: CGFloat) {
        clampedAnchor(
            centerX: centerX,
            bottomY: bottomY,
            panelWidth: 0,
            panelHeight: panelHeight,
            bounds: bounds
        )
    }

    /// Width-aware clamping keeping the lyrics pill inside `bounds` horizontally and below
    /// the macOS menu bar / notch (`bounds.maxY - panelHeight - 8`) vertically.
    nonisolated static func clampedAnchor(
        centerX: CGFloat,
        bottomY: CGFloat,
        panelWidth: CGFloat,
        panelHeight: CGFloat,
        bounds: NSRect
    ) -> (centerX: CGFloat, bottomY: CGFloat) {
        let edgeMargin: CGFloat = 12
        let minimumHorizontalPadding: CGFloat = 80
        let halfWidthInset: CGFloat = panelWidth > 0
            ? (panelWidth / 2 + edgeMargin)
            : minimumHorizontalPadding
        let horizontalInset = max(minimumHorizontalPadding, halfWidthInset)

        let clampedX: CGFloat
        if bounds.width <= horizontalInset * 2 {
            clampedX = bounds.midX
        } else {
            clampedX = min(max(centerX, bounds.minX + horizontalInset), bounds.maxX - horizontalInset)
        }

        let minBottomY = bounds.minY - 12
        let maxBottomY = max(minBottomY, bounds.maxY - panelHeight - 8)
        let clampedY = min(max(bottomY, minBottomY), maxBottomY)
        return (clampedX, clampedY)
    }

    /// Applies subtle `±10pt` magnetic horizontal snap to `screenMidX` during user drag unless `⌘` is held.
    nonisolated static func magneticallySnappedCenterX(
        _ centerX: CGFloat,
        screenMidX: CGFloat,
        threshold: CGFloat = FloatingLyricsPanelController.magneticCenterSnapThreshold,
        modifiers: NSEvent.ModifierFlags
    ) -> (centerX: CGFloat, didSnap: Bool) {
        guard !modifiers.contains(.command) else {
            return (centerX, false)
        }
        if abs(centerX - screenMidX) <= threshold {
            return (screenMidX, true)
        }
        return (centerX, false)
    }

    /// O(1) Smart Cursor Dodge hit-test against the measured pill screen rect outset by `14pt`.
    nonisolated static func isCursorInDodgeZone(
        mouseLocation: NSPoint,
        pillScreenFrame: NSRect,
        outset: CGFloat = FloatingLyricsPanelController.cursorDodgeOutset
    ) -> Bool {
        guard !pillScreenFrame.isEmpty else { return false }
        return pillScreenFrame.insetBy(dx: -outset, dy: -outset).contains(mouseLocation)
    }

    // MARK: - Display Identification

    nonisolated static func displayIdentifier(for displayID: CGDirectDisplayID) -> String {
        "\(CGDisplayVendorNumber(displayID))-\(CGDisplayModelNumber(displayID))-\(CGDisplaySerialNumber(displayID))-\(CGDisplayIsBuiltin(displayID))"
    }

    static func displayIdentifier(for screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return displayIdentifier(for: CGDirectDisplayID(number.uint32Value))
    }

    private func currentDisplayDescriptors() -> [DisplayDescriptor] {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return [] }

        var rawEntries: [(index: Int, baseID: String, screen: NSScreen)] = []
        rawEntries.reserveCapacity(screens.count)
        for (index, screen) in screens.enumerated() {
            let baseID = Self.displayIdentifier(for: screen) ?? "unknown-\(index)"
            rawEntries.append((index, baseID, screen))
        }

        // Disambiguate rare identical monitors with EDID serial 0 while keeping the exact standard
        // `"vendor-model-serial-builtin"` format for all unique displays.
        let counts = Dictionary(grouping: rawEntries, by: \.baseID).mapValues(\.count)
        var resolvedIDs = Array(repeating: "", count: rawEntries.count)
        for (baseID, count) in counts {
            let matching = rawEntries.filter { $0.baseID == baseID }
            if count == 1, let only = matching.first {
                resolvedIDs[only.index] = baseID
            } else {
                let ordered = matching.sorted { lhs, rhs in
                    if lhs.screen.frame.origin.x != rhs.screen.frame.origin.x {
                        return lhs.screen.frame.origin.x < rhs.screen.frame.origin.x
                    }
                    return lhs.screen.frame.origin.y < rhs.screen.frame.origin.y
                }
                for (offset, entry) in ordered.enumerated() {
                    resolvedIDs[entry.index] = offset == 0 ? baseID : "\(baseID)#\(offset + 1)"
                }
            }
        }

        return rawEntries.map { entry in
            DisplayDescriptor(
                id: resolvedIDs[entry.index],
                frame: entry.screen.frame,
                visibleFrame: entry.screen.visibleFrame
            )
        }
    }

    private func currentMainDisplay(in displays: [DisplayDescriptor]) -> DisplayDescriptor? {
        guard !displays.isEmpty else { return nil }
        if let mainScreen = NSScreen.main {
            if let match = displays.first(where: { $0.frame == mainScreen.frame && $0.visibleFrame == mainScreen.visibleFrame }) {
                return match
            }
            if let mainID = Self.displayIdentifier(for: mainScreen),
               let match = displays.first(where: { $0.id == mainID })
            {
                return match
            }
        }
        return displays.first
    }

    // MARK: - Positioning & Persistence

    private func restoreOrCenterPosition() {
        let displays = currentDisplayDescriptors()
        let mainDisplay = currentMainDisplay(in: displays)
        let size = Self.constantPanelSize(for: model.settings)

        if !anchorStore.isEmpty,
           let resolved = anchorStore.resolveTarget(
               for: displays,
               mainDisplayID: mainDisplay?.id,
               currentDisplayID: activeDisplayID
           )
        {
            activeDisplayID = resolved.display.id
            let absolute = resolved.anchor.absoluteAnchor(in: resolved.display.visibleFrame)
            anchorCenterX = absolute.centerX
            anchorBottomY = absolute.bottomY
            applyAnchoredFrame(size: size, display: false, preferredDisplay: resolved.display)
            return
        }

        // Seamless migration from v2 global `(centerX.v2, bottomY.v2)` into per-display normalized anchors.
        if userDefaults.object(forKey: Self.centerXKey) != nil,
           userDefaults.object(forKey: Self.bottomYKey) != nil
        {
            let legacyCenterX = CGFloat(userDefaults.double(forKey: Self.centerXKey))
            let legacyBottomY = CGFloat(userDefaults.double(forKey: Self.bottomYKey))

            if let migrated = anchorStore.migrateLegacyV2(
                centerX: legacyCenterX,
                bottomY: legacyBottomY,
                displays: displays,
                mainDisplayID: mainDisplay?.id,
                panelWidth: effectiveClampWidth(for: size),
                panelHeight: size.height
            ) {
                activeDisplayID = migrated.display.id
                anchorStore.save(to: userDefaults)
                let absolute = migrated.anchor.absoluteAnchor(in: migrated.display.visibleFrame)
                anchorCenterX = absolute.centerX
                anchorBottomY = absolute.bottomY
                applyAnchoredFrame(size: size, display: false, preferredDisplay: migrated.display)
            } else {
                anchorCenterX = legacyCenterX
                anchorBottomY = legacyBottomY
                applyAnchoredFrame(size: size, display: false)
            }
            return
        }

        // Clean first launch (remove any stale v1 origin keys so old drift never carries over).
        userDefaults.removeObject(forKey: Self.legacyOriginXKey)
        userDefaults.removeObject(forKey: Self.legacyOriginYKey)
        centerNearBottomOfMainScreen()
    }

    private func centerNearBottomOfMainScreen() {
        let displays = currentDisplayDescriptors()
        guard let targetDisplay = currentMainDisplay(in: displays) else { return }
        activeDisplayID = targetDisplay.id
        let visible = targetDisplay.visibleFrame
        anchorCenterX = visible.midX
        anchorBottomY = visible.minY + 12
        applyAnchoredFrame(
            size: Self.constantPanelSize(for: model.settings),
            display: true,
            preferredDisplay: targetDisplay
        )
    }

    private func effectiveClampWidth(for panelSize: NSSize) -> CGFloat {
        let configuredWidth = CGFloat(model.settings.maxOverlayWidth)
        let measuredWidth = measuredPillRectInPanel?.width ?? 0
        return min(panelSize.width, max(configuredWidth, measuredWidth))
    }

    private func applyAnchoredFrame(
        size: NSSize,
        display: Bool,
        preferredDisplay: DisplayDescriptor? = nil
    ) {
        let interactiveHeight = max(size.height, Self.constantPanelSize(for: model.settings).height)
        let clamped = clampedAnchorOnAvailableScreens(
            centerX: anchorCenterX,
            bottomY: anchorBottomY,
            panelWidth: effectiveClampWidth(for: size),
            panelHeight: interactiveHeight,
            preferredDisplay: preferredDisplay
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
        panelWidth: CGFloat,
        panelHeight: CGFloat,
        preferredDisplay: DisplayDescriptor? = nil
    ) -> (centerX: CGFloat, bottomY: CGFloat) {
        if let preferredDisplay {
            return Self.clampedAnchor(
                centerX: centerX,
                bottomY: bottomY,
                panelWidth: panelWidth,
                panelHeight: panelHeight,
                bounds: preferredDisplay.visibleFrame
            )
        }

        let displays = currentDisplayDescriptors()
        guard !displays.isEmpty else { return (centerX, bottomY) }

        let probeRect = NSRect(
            x: centerX - max(1, panelWidth) / 2,
            y: bottomY,
            width: max(1, panelWidth),
            height: max(1, panelHeight)
        )
        let targetDisplay = DisplayAnchorStore.bestMatchingDisplay(for: probeRect, in: displays)
            ?? displays.first(where: { $0.id == activeDisplayID })
            ?? currentMainDisplay(in: displays)
            ?? displays[0]

        activeDisplayID = targetDisplay.id
        return Self.clampedAnchor(
            centerX: centerX,
            bottomY: bottomY,
            panelWidth: panelWidth,
            panelHeight: panelHeight,
            bounds: targetDisplay.visibleFrame
        )
    }

    private func handleUserWindowMove() {
        var frame = panel.frame
        let displays = currentDisplayDescriptors()
        let targetDisplay = DisplayAnchorStore.bestMatchingDisplay(for: frame, in: displays)
            ?? currentMainDisplay(in: displays)
            ?? displays.first

        if let targetDisplay {
            let isUserDragging = NSEvent.pressedMouseButtons != 0
            let snap: (centerX: CGFloat, didSnap: Bool)
            if isUserDragging {
                snap = Self.magneticallySnappedCenterX(
                    frame.midX,
                    screenMidX: targetDisplay.visibleFrame.midX,
                    modifiers: NSEvent.modifierFlags
                )
            } else {
                snap = (frame.midX, false)
            }

            if snap.didSnap {
                if !isMagneticallySnapped {
                    isMagneticallySnapped = true
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                }
                if abs(snap.centerX - frame.midX) > 0.5 {
                    let snappedOrigin = NSPoint(
                        x: (snap.centerX - frame.width / 2).rounded(),
                        y: frame.origin.y
                    )
                    isUpdatingFrameProgrammatically = true
                    panel.setFrameOrigin(snappedOrigin)
                    isUpdatingFrameProgrammatically = false
                    frame = panel.frame
                }
            } else {
                isMagneticallySnapped = false
            }

            anchorCenterX = snap.didSnap ? snap.centerX : frame.midX
            anchorBottomY = frame.minY
            activeDisplayID = targetDisplay.id

            let relative = ScreenRelativeAnchor.fromAbsolute(
                centerX: anchorCenterX,
                bottomY: anchorBottomY,
                in: targetDisplay.visibleFrame
            )
            pendingPositionSave = PendingPositionSave(
                displayID: targetDisplay.id,
                anchor: relative,
                topology: DisplayAnchorStore.topologyKey(for: displays)
            )
        } else {
            anchorCenterX = frame.midX
            anchorBottomY = frame.minY
        }

        scheduleDebouncedPositionSave()
    }

    private func handleScreenParametersDidChange() {
        let displays = currentDisplayDescriptors()
        guard !displays.isEmpty else { return }

        // Commit any pending drag save for a display before switching layouts, so unplugging an
        // external monitor right after dragging preserves its anchor without overwriting it.
        if hasPendingPositionSave {
            flushPendingPositionSave()
        }

        isMagneticallySnapped = false
        let mainID = currentMainDisplay(in: displays)?.id
        let size = Self.constantPanelSize(for: model.settings)

        if let resolved = anchorStore.resolveTarget(
            for: displays,
            mainDisplayID: mainID,
            currentDisplayID: activeDisplayID
        ) {
            activeDisplayID = resolved.display.id
            let absolute = resolved.anchor.absoluteAnchor(in: resolved.display.visibleFrame)
            anchorCenterX = absolute.centerX
            anchorBottomY = absolute.bottomY
            applyAnchoredFrame(size: size, display: true, preferredDisplay: resolved.display)
        } else {
            applyAnchoredFrame(size: size, display: true)
        }
    }

    // MARK: - Debounced Position Persistence

    private func scheduleDebouncedPositionSave() {
        hasPendingPositionSave = true
        pendingPositionSaveTask?.cancel()
        pendingPositionSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.positionSaveDebounceNanoseconds)
            guard !Task.isCancelled else { return }
            self?.finalizeDragAndPersistIfIdle()
        }
    }

    private func finalizeDragAndPersistIfIdle() {
        // Never yank or clamp the panel out from under the cursor while the user is still dragging.
        if NSEvent.pressedMouseButtons != 0 {
            scheduleDebouncedPositionSave()
            return
        }

        isMagneticallySnapped = false

        // Clamp final resting position so the panel never remains behind the menu bar/notch or off-edge.
        let size = Self.constantPanelSize(for: model.settings)
        applyAnchoredFrame(size: size, display: true)

        let displays = currentDisplayDescriptors()
        let currentFrame = NSRect(
            x: anchorCenterX - size.width / 2,
            y: anchorBottomY,
            width: size.width,
            height: size.height
        )
        if let targetDisplay = DisplayAnchorStore.bestMatchingDisplay(for: currentFrame, in: displays)
            ?? displays.first(where: { $0.id == activeDisplayID })
            ?? currentMainDisplay(in: displays)
            ?? displays.first
        {
            activeDisplayID = targetDisplay.id
            let relative = ScreenRelativeAnchor.fromAbsolute(
                centerX: anchorCenterX,
                bottomY: anchorBottomY,
                in: targetDisplay.visibleFrame
            )
            pendingPositionSave = PendingPositionSave(
                displayID: targetDisplay.id,
                anchor: relative,
                topology: DisplayAnchorStore.topologyKey(for: displays)
            )
        }

        flushPendingPositionSave()
    }

    private func flushPendingPositionSave() {
        pendingPositionSaveTask?.cancel()
        pendingPositionSaveTask = nil
        guard hasPendingPositionSave else { return }
        hasPendingPositionSave = false

        if let pending = pendingPositionSave {
            pendingPositionSave = nil
            anchorStore.recordPlacement(
                displayID: pending.displayID,
                anchor: pending.anchor,
                topology: pending.topology
            )
            anchorStore.save(to: userDefaults)
        }

        // Maintain v2 fallback keys for downgrade safety.
        userDefaults.set(Double(anchorCenterX), forKey: Self.centerXKey)
        userDefaults.set(Double(anchorBottomY), forKey: Self.bottomYKey)
    }

    // MARK: - Smart Cursor Dodge ("Auto-Fade Near Mouse")

    private var shouldMonitorCursorDodge: Bool {
        isCursorDodgeEnabled
            && panel.isVisible
            && model.settings.isClickThroughLocked
            && !model.isInteractiveMode
    }

    private func updateCursorDodgeMonitoring() {
        if shouldMonitorCursorDodge {
            installCursorDodgeMonitorIfNeeded()
            evaluateCursorDodge(mouseLocation: NSEvent.mouseLocation)
        } else {
            uninstallCursorDodgeMonitor()
            setCursorDodging(false)
        }
    }

    private func installCursorDodgeMonitorIfNeeded() {
        if globalCursorDodgeMonitor == nil {
            globalCursorDodgeMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged]
            ) { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.evaluateCursorDodge(mouseLocation: NSEvent.mouseLocation)
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.evaluateCursorDodge(mouseLocation: NSEvent.mouseLocation)
                    }
                }
            }
        }

        if localCursorDodgeMonitor == nil {
            localCursorDodgeMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged]
            ) { [weak self] event in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.evaluateCursorDodge(mouseLocation: NSEvent.mouseLocation)
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.evaluateCursorDodge(mouseLocation: NSEvent.mouseLocation)
                    }
                }
                return event
            }
        }
    }

    private func uninstallCursorDodgeMonitor() {
        if let globalCursorDodgeMonitor {
            NSEvent.removeMonitor(globalCursorDodgeMonitor)
            self.globalCursorDodgeMonitor = nil
        }
        if let localCursorDodgeMonitor {
            NSEvent.removeMonitor(localCursorDodgeMonitor)
            self.localCursorDodgeMonitor = nil
        }
    }

    private func evaluateCursorDodge(mouseLocation: NSPoint) {
        guard shouldMonitorCursorDodge else {
            setCursorDodging(false)
            return
        }
        let dodging = Self.isCursorInDodgeZone(
            mouseLocation: mouseLocation,
            pillScreenFrame: currentPillScreenFrame()
        )
        setCursorDodging(dodging)
    }

    private func setCursorDodging(_ dodging: Bool) {
        guard isCursorDodging != dodging else { return }
        isCursorDodging = dodging
        onCursorHoverDodgeChanged?(dodging)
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
        // Fallback: tight lower pill portion of the constant interactive panel frame.
        let horizontalInset = max(FloatingLyricsView.panelHorizontalPadding, Self.shadowClearanceHorizontal)
        let bottomInset = FloatingLyricsView.panelBottomPadding
        let topReserve = max(FloatingLyricsView.panelTopPadding, Self.shadowClearanceTop)
            + max(0, Self.shadowClearanceBottom - FloatingLyricsView.panelBottomPadding)
            + FloatingLyricsView.controlBarAllowance
        return NSRect(
            x: panelFrame.minX + horizontalInset,
            y: panelFrame.minY + bottomInset,
            width: max(40, panelFrame.width - horizontalInset * 2),
            height: max(40, panelFrame.height - topReserve - bottomInset)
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
            if isActive {
                setCursorDodging(false)
            }
            updateCursorDodgeMonitoring()
        }

        // Poll modifier flags & cursor ONLY while Option is actively held or interactive mode is active.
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
                self.handleUserWindowMove()
            }
        }

        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleScreenParametersDidChange()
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
