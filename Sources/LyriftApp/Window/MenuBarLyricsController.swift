import AppKit
import LyriftCore

/// Action callbacks for the native menu bar inline lyrics `NSStatusItem`.
public struct MenuBarLyricsActions {
    public var onPrimaryClick: (() -> Void)?
    public var onToggleFloatingLyrics: (() -> Void)?
    public var onToggleClickThrough: (() -> Void)?
    public var onOpenFullLyrics: (() -> Void)?
    public var onOpenPreferences: (() -> Void)?
    public var onQuit: (() -> Void)?

    public init(
        onPrimaryClick: (() -> Void)? = nil,
        onToggleFloatingLyrics: (() -> Void)? = nil,
        onToggleClickThrough: (() -> Void)? = nil,
        onOpenFullLyrics: (() -> Void)? = nil,
        onOpenPreferences: (() -> Void)? = nil,
        onQuit: (() -> Void)? = nil
    ) {
        self.onPrimaryClick = onPrimaryClick
        self.onToggleFloatingLyrics = onToggleFloatingLyrics
        self.onToggleClickThrough = onToggleClickThrough
        self.onOpenFullLyrics = onOpenFullLyrics
        self.onOpenPreferences = onOpenPreferences
        self.onQuit = onQuit
    }
}

/// Localized labels for the status item's right-click context menu.
/// Defaults reuse existing `L10n` entries so no CJK strings are duplicated outside `L10n.swift`,
/// while allowing Wave 2 to inject newly added `L10n` keys (e.g. Full Lyrics).
public struct MenuBarLyricsLabels: Equatable, Sendable {
    public var showFloatingLyrics: String
    public var hideFloatingLyrics: String
    public var lockClickThrough: String
    public var unlockClickThrough: String
    public var openFullLyrics: String
    public var preferences: String
    public var quit: String

    public init(
        showFloatingLyrics: String = L10n.MenuBar.showOverlayHelp,
        hideFloatingLyrics: String = L10n.MenuBar.hideOverlayHelp,
        lockClickThrough: String = L10n.Overlay.lockClickThroughHelp,
        unlockClickThrough: String = L10n.Overlay.unlockClickThroughHelp,
        openFullLyrics: String = "Open Full Lyrics",
        preferences: String = "\(L10n.Settings.shortcutPreferences)…",
        quit: String = L10n.MenuBar.quit
    ) {
        self.showFloatingLyrics = showFloatingLyrics
        self.hideFloatingLyrics = hideFloatingLyrics
        self.lockClickThrough = lockClickThrough
        self.unlockClickThrough = unlockClickThrough
        self.openFullLyrics = openFullLyrics
        self.preferences = preferences
        self.quit = quit
    }
}

/// Live overlay flags reflected in the status item's right-click context menu.
public struct MenuBarLyricsState: Equatable, Sendable {
    public var isOverlayVisible: Bool
    public var isClickThroughLocked: Bool

    public init(isOverlayVisible: Bool = true, isClickThroughLocked: Bool = true) {
        self.isOverlayVisible = isOverlayVisible
        self.isClickThroughLocked = isClickThroughLocked
    }
}

/// Dedicated native `NSStatusItem` controller for Menu Bar inline lyrics.
///
/// Created ONLY when enabled and removed via `NSStatusBar.system.removeStatusItem` when disabled
/// (zero status-bar clutter or memory overhead when off). Uses attributed `12.5pt medium` text with
/// strict width & MacBook-notch clamping so lyric line updates never cause SwiftUI `MenuBarExtra` jitter.
@MainActor
public final class MenuBarLyricsController: NSObject, NSMenuDelegate {
    public static let minAllowedWidth: CGFloat = 100
    public static let maxAllowedWidth: CGFloat = 360
    public static let defaultMaxWidth: CGFloat = 220
    public static let horizontalChromePadding: CGFloat = 14
    public static let lyricFont: NSFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)

    public private(set) var isEnabled: Bool = false
    public private(set) var maxWidth: CGFloat
    public private(set) var currentText: String = ""
    public private(set) var state: MenuBarLyricsState
    /// Optional custom menu labels (when `nil`, resolves live from `L10n` on each menu open).
    public var labels: MenuBarLyricsLabels?
    public var actions: MenuBarLyricsActions

    /// True while a live `NSStatusItem` is installed in `NSStatusBar.system`.
    public var isStatusItemInstalled: Bool {
        statusItem != nil
    }

    private var statusItem: NSStatusItem?

    public init(
        maxWidth: CGFloat = MenuBarLyricsController.defaultMaxWidth,
        state: MenuBarLyricsState = MenuBarLyricsState(),
        labels: MenuBarLyricsLabels? = nil,
        actions: MenuBarLyricsActions = MenuBarLyricsActions()
    ) {
        self.maxWidth = Self.clampedMaxWidth(maxWidth)
        self.state = state
        self.labels = labels
        self.actions = actions
        super.init()
    }

    /// Enables or disables the inline menu bar lyrics status item.
    /// Disabling removes the item cleanly from `NSStatusBar.system`.
    public func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled

        if enabled {
            installStatusItemIfNeeded()
            renderCurrentText()
        } else {
            removeStatusItem()
        }
    }

    /// Updates the maximum width budget (clamped cleanly to `[100, 360]` and notch-safe screen space).
    public func setMaxWidth(_ width: CGFloat) {
        let clamped = Self.clampedMaxWidth(width)
        guard abs(maxWidth - clamped) > 0.5 else { return }
        maxWidth = clamped
        if isEnabled {
            renderCurrentText()
        }
    }

    /// Updates the displayed menu bar lyric line. Empty or `nil` text hides the item cleanly
    /// without leaving a blank spacer in the menu bar.
    public func update(text: String?) {
        let sanitized = Self.sanitizeDisplayText(text ?? "")
        guard currentText != sanitized else { return }
        currentText = sanitized
        if isEnabled {
            renderCurrentText()
        }
    }

    /// Updates the toggle state reflected in the right-click context menu.
    public func updateState(_ newState: MenuBarLyricsState) {
        state = newState
    }

    /// Removes the status item and clears closures on shutdown.
    public func tearDown() {
        isEnabled = false
        removeStatusItem()
        actions = MenuBarLyricsActions()
    }

    // MARK: - Pure Formatting & Notch-Safe Width Helpers

    public static func clampedMaxWidth(_ width: CGFloat) -> CGFloat {
        guard width.isFinite else { return defaultMaxWidth }
        return min(maxAllowedWidth, max(minAllowedWidth, width))
    }

    public static func sanitizeDisplayText(_ raw: String) -> String {
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Builds crisp `12.5pt medium` attributed text with tail truncation.
    /// Deliberately leaves `.foregroundColor` unset so `NSStatusBarButton` automatically inherits
    /// the menu bar's native vibrant light/dark appearance across wallpaper and display changes.
    public static func attributedLyricString(for text: String, font: NSFont = MenuBarLyricsController.lyricFont) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = .left
        paragraph.allowsDefaultTighteningForTruncation = true

        return NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .paragraphStyle: paragraph
            ]
        )
    }

    /// Computes the effective width cap taking MacBook Pro notch `auxiliaryTopRightArea` into account.
    public static func effectiveMaxWidth(
        configuredMaxWidth: CGFloat,
        auxiliaryTopRightWidth: CGFloat? = nil
    ) -> CGFloat {
        let clamped = clampedMaxWidth(configuredMaxWidth)
        if let rightWidth = auxiliaryTopRightWidth, rightWidth > 0 {
            // Reserve space for Control Center, Clock, Wi-Fi, Battery, and Lyrift's primary icon.
            let notchSafeCap = max(minAllowedWidth, floor(rightWidth * 0.45))
            return min(clamped, notchSafeCap)
        }
        return clamped
    }

    /// Returns `NSStatusItem.variableLength` when `text` fits comfortably within the budget,
    /// or the exact capped width so AppKit truncates long lyrics with an ellipsis instead of
    /// overflowing behind a MacBook notch.
    public static func resolvedStatusItemLength(
        for text: String,
        maxWidth: CGFloat,
        font: NSFont = MenuBarLyricsController.lyricFont,
        auxiliaryTopRightWidth: CGFloat? = nil
    ) -> CGFloat {
        let sanitized = sanitizeDisplayText(text)
        guard !sanitized.isEmpty else { return NSStatusItem.variableLength }

        let cap = effectiveMaxWidth(
            configuredMaxWidth: maxWidth,
            auxiliaryTopRightWidth: auxiliaryTopRightWidth
        )
        let measured = ceil((sanitized as NSString).size(withAttributes: [.font: font]).width)
        let desired = measured + horizontalChromePadding
        return desired > cap ? cap : NSStatusItem.variableLength
    }

    // MARK: - Context Menu Construction

    /// Builds the right-click context menu reflecting current visibility and click-through state.
    public func makeContextMenu() -> NSMenu {
        let resolvedLabels = labels ?? MenuBarLyricsLabels()
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        let toggleOverlayTitle = state.isOverlayVisible
            ? resolvedLabels.hideFloatingLyrics
            : resolvedLabels.showFloatingLyrics
        let toggleOverlayItem = NSMenuItem(
            title: toggleOverlayTitle,
            action: #selector(handleToggleFloatingLyrics(_:)),
            keyEquivalent: ""
        )
        toggleOverlayItem.target = self
        toggleOverlayItem.isEnabled = actions.onToggleFloatingLyrics != nil
        menu.addItem(toggleOverlayItem)

        let toggleLockTitle = state.isClickThroughLocked
            ? resolvedLabels.unlockClickThrough
            : resolvedLabels.lockClickThrough
        let toggleLockItem = NSMenuItem(
            title: toggleLockTitle,
            action: #selector(handleToggleClickThrough(_:)),
            keyEquivalent: ""
        )
        toggleLockItem.target = self
        toggleLockItem.isEnabled = actions.onToggleClickThrough != nil
        menu.addItem(toggleLockItem)

        menu.addItem(.separator())

        let fullLyricsItem = NSMenuItem(
            title: resolvedLabels.openFullLyrics,
            action: #selector(handleOpenFullLyrics(_:)),
            keyEquivalent: ""
        )
        fullLyricsItem.target = self
        fullLyricsItem.isEnabled = actions.onOpenFullLyrics != nil
        menu.addItem(fullLyricsItem)

        let preferencesItem = NSMenuItem(
            title: resolvedLabels.preferences,
            action: #selector(handleOpenPreferences(_:)),
            keyEquivalent: ","
        )
        preferencesItem.target = self
        preferencesItem.isEnabled = actions.onOpenPreferences != nil
        menu.addItem(preferencesItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: resolvedLabels.quit,
            action: #selector(handleQuit(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = self
        quitItem.isEnabled = true
        menu.addItem(quitItem)

        return menu
    }

    // MARK: - NSMenuDelegate

    public func menuDidClose(_ menu: NSMenu) {
        // Restore nil menu immediately after context menu dismissal so normal left-clicks
        // continue invoking `handleStatusItemClick(_:)` directly.
        if statusItem?.menu === menu {
            statusItem?.menu = nil
        }
    }

    // MARK: - Private NSStatusItem Management

    private func installStatusItemIfNeeded() {
        guard statusItem == nil else { return }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.lineBreakMode = .byTruncatingTail
            button.cell?.truncatesLastVisibleLine = true
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        statusItem = item
    }

    private func removeStatusItem() {
        guard let item = statusItem else { return }
        item.menu = nil
        NSStatusBar.system.removeStatusItem(item)
        statusItem = nil
    }

    private func renderCurrentText() {
        guard let item = statusItem, let button = item.button else { return }

        guard !currentText.isEmpty else {
            button.attributedTitle = NSAttributedString(string: "")
            button.toolTip = nil
            item.isVisible = false
            return
        }

        let auxiliaryWidth = currentScreenAuxiliaryTopRightWidth()
        let resolvedLength = Self.resolvedStatusItemLength(
            for: currentText,
            maxWidth: maxWidth,
            auxiliaryTopRightWidth: auxiliaryWidth
        )
        if item.length != resolvedLength {
            item.length = resolvedLength
        }

        button.attributedTitle = Self.attributedLyricString(for: currentText)
        button.toolTip = currentText
        button.setAccessibilityLabel(currentText)
        if !item.isVisible {
            item.isVisible = true
        }
    }

    private func currentScreenAuxiliaryTopRightWidth() -> CGFloat? {
        let screen = statusItem?.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let rect = screen?.auxiliaryTopRightArea, rect.width > 0 else {
            return nil
        }
        return rect.width
    }

    // MARK: - Actions

    @objc
    private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isContextClick = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)

        if isContextClick, let item = statusItem {
            let menu = makeContextMenu()
            item.menu = menu
            sender.performClick(nil)
            // Belt-and-suspenders reset alongside `menuDidClose(_:)`.
            item.menu = nil
            return
        }

        actions.onPrimaryClick?()
    }

    @objc
    private func handleToggleFloatingLyrics(_ sender: Any?) {
        actions.onToggleFloatingLyrics?()
    }

    @objc
    private func handleToggleClickThrough(_ sender: Any?) {
        actions.onToggleClickThrough?()
    }

    @objc
    private func handleOpenFullLyrics(_ sender: Any?) {
        actions.onOpenFullLyrics?()
    }

    @objc
    private func handleOpenPreferences(_ sender: Any?) {
        actions.onOpenPreferences?()
    }

    @objc
    private func handleQuit(_ sender: Any?) {
        if let onQuit = actions.onQuit {
            onQuit()
        } else {
            NSApplication.shared.terminate(nil)
        }
    }
}
