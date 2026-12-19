import AppKit
import LyriftCore
import Observation
import QuartzCore
import SwiftUI

// MARK: - Settings Navigation State

enum SettingsTab: String, CaseIterable, Identifiable {
    case appearance
    case overlay
    case general

    var id: String { rawValue }

    var toolbarItemIdentifier: NSToolbarItem.Identifier {
        NSToolbarItem.Identifier("com.lyrift.settings.tab.\(rawValue)")
    }

    var title: String {
        switch self {
        case .appearance: return L10n.Settings.tabAppearance
        case .overlay: return L10n.Settings.tabOverlay
        case .general: return L10n.Settings.tabGeneral
        }
    }

    var symbolName: String {
        switch self {
        case .appearance: return "paintbrush.pointed"
        case .overlay: return "macwindow.on.rectangle"
        case .general: return "gearshape"
        }
    }

    var shortcutNumber: Int {
        switch self {
        case .appearance: return 1
        case .overlay: return 2
        case .general: return 3
        }
    }

    var toolTip: String {
        "\(title) (⌘\(shortcutNumber))"
    }

    var preferredContentHeight: CGFloat {
        switch self {
        case .appearance: return 640
        case .overlay: return 500
        case .general: return 620
        }
    }

    static func from(toolbarItemIdentifier: NSToolbarItem.Identifier) -> SettingsTab? {
        allCases.first { $0.toolbarItemIdentifier == toolbarItemIdentifier }
    }
}

@MainActor
@Observable
final class SettingsNavigationState {
    var selectedTab: SettingsTab = .appearance
}

// MARK: - Native Toolbar Preferences Window Controller

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    static let windowWidth: CGFloat = 520
    private static let screenVerticalMargin: CGFloat = 24
    private static let minClampedFrameHeight: CGFloat = 300

    private let model: AppModel
    private let navigationState = SettingsNavigationState()
    private var window: NSWindow?
    private var lastWindowTopLeft: NSPoint?

    var isKeyWindow: Bool {
        window?.isKeyWindow ?? false
    }

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    func show() {
        // Sync overlay preview gating BEFORE setting `isSettingsWindowOpen = true` so reopening
        // directly to the General tab never flashes a hidden desktop overlay for a frame.
        syncOverlayPreviewPreference()
        // Opening the window refreshes Launch at Login status via `AppModel.isSettingsWindowOpen`.
        model.isSettingsWindowOpen = true

        if let window {
            refreshToolbarAppearance(on: window)
            resizeWindow(for: navigationState.selectedTab, animated: false)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingController(
            rootView: SettingsView(model: model, navigationState: navigationState)
        )
        hosting.sizingOptions = []

        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.tabbingMode = .disallowed
        window.toolbarStyle = .preference
        window.toolbar = makeToolbar()
        window.title = navigationState.selectedTab.title
        // Keep false under Swift ARC so `close()` never over-releases; we release `self.window`
        // and detach `contentViewController` in `windowWillClose(_:)` to reclaim Settings memory.
        window.isReleasedWhenClosed = false
        window.delegate = self

        let targetScreen = screen(forSavedTopLeft: lastWindowTopLeft)
        let initialFrameSize = clampedFrameSize(
            for: navigationState.selectedTab,
            on: window,
            screen: targetScreen
        )
        window.setFrame(NSRect(origin: window.frame.origin, size: initialFrameSize), display: false)

        if let savedTopLeft = lastWindowTopLeft {
            positionWindow(window, atTopLeft: savedTopLeft, screen: targetScreen)
        } else {
            window.center()
            clampWindowOriginToVisibleFrame(window, screen: targetScreen)
        }

        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func selectTab(_ tab: SettingsTab, animated: Bool = true) {
        let didChange = navigationState.selectedTab != tab
        navigationState.selectedTab = tab
        syncOverlayPreviewPreference()

        if let window {
            window.toolbar?.selectedItemIdentifier = tab.toolbarItemIdentifier
            window.title = tab.title
            if didChange {
                resizeWindow(for: tab, animated: animated)
            }
        }

        if tab == .general {
            // The General tab refreshes Launch at Login status in its own `onAppear`.
            Task { [weak model] in
                await model?.refreshCacheCount()
            }
        }
    }

    private func syncOverlayPreviewPreference() {
        model.settingsForceOverlayPreview = (navigationState.selectedTab != .general)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // The user may be coming back from approving the login item in System Settings.
        model.refreshLaunchAtLoginStatus()
    }

    // An open Settings window keeps the overlay visible as a live preview; a minimized one must not.
    func windowDidMiniaturize(_ notification: Notification) {
        model.isSettingsWindowOpen = false
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        syncOverlayPreviewPreference()
        model.isSettingsWindowOpen = true
    }

    func windowWillClose(_ notification: Notification) {
        let closingWindow = (notification.object as? NSWindow) ?? window
        if let closingWindow {
            lastWindowTopLeft = NSPoint(x: closingWindow.frame.minX, y: closingWindow.frame.maxY)
            closingWindow.delegate = nil
            if let toolbar = closingWindow.toolbar {
                for item in toolbar.items {
                    item.target = nil
                    item.action = nil
                }
                toolbar.delegate = nil
            }
            closingWindow.toolbar = nil
            closingWindow.contentViewController = nil
        }

        if closingWindow == nil || closingWindow === self.window {
            self.window = nil
        }
        if NSColorPanel.sharedColorPanelExists {
            // Without the color wells it edits, the panel would linger on screen and do nothing.
            NSColorPanel.shared.close()
        }
        // Clear `isSettingsWindowOpen` BEFORE resetting `settingsForceOverlayPreview` so closing
        // from the General tab never briefly pops a hidden overlay open.
        model.isSettingsWindowOpen = false
        model.settingsForceOverlayPreview = true
    }

    // MARK: - Toolbar Setup & Delegate

    private func makeToolbar() -> NSToolbar {
        let toolbar = NSToolbar(identifier: NSToolbar.Identifier("com.lyrift.settings.toolbar"))
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.displayMode = .iconAndLabel
        toolbar.selectedItemIdentifier = navigationState.selectedTab.toolbarItemIdentifier
        return toolbar
    }

    private func refreshToolbarAppearance(on window: NSWindow) {
        if let items = window.toolbar?.items {
            for item in items {
                if let tab = SettingsTab.from(toolbarItemIdentifier: item.itemIdentifier) {
                    item.label = tab.title
                    item.paletteLabel = tab.title
                    item.toolTip = tab.toolTip
                }
            }
        }
        window.toolbar?.selectedItemIdentifier = navigationState.selectedTab.toolbarItemIdentifier
        window.title = navigationState.selectedTab.title
    }

    @objc private func handleToolbarSelection(_ sender: NSToolbarItem) {
        guard let tab = SettingsTab.from(toolbarItemIdentifier: sender.itemIdentifier) else {
            return
        }
        selectTab(tab, animated: true)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarItemIdentifier)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarItemIdentifier)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarItemIdentifier)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let tab = SettingsTab.from(toolbarItemIdentifier: itemIdentifier) else {
            return nil
        }

        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = tab.title
        item.paletteLabel = tab.title
        item.toolTip = tab.toolTip
        item.image = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: tab.title)
        item.target = self
        item.action = #selector(handleToolbarSelection(_:))
        return item
    }

    // MARK: - Top-Left-Anchored Window Positioning & Resizing

    private func screen(forSavedTopLeft topLeft: NSPoint?) -> NSScreen? {
        if let topLeft {
            if let matched = NSScreen.screens.first(where: { screen in
                screen.frame.contains(NSPoint(x: topLeft.x + 20, y: topLeft.y - 20))
            }) {
                return matched
            }
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func clampedFrameSize(
        for tab: SettingsTab,
        on window: NSWindow,
        screen: NSScreen?
    ) -> NSSize {
        let targetContentSize = NSSize(width: Self.windowWidth, height: tab.preferredContentHeight)
        var targetFrameSize = window.frameRect(
            forContentRect: NSRect(origin: .zero, size: targetContentSize)
        ).size

        if let visibleFrame = (screen ?? window.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            let maxFrameHeight = max(
                Self.minClampedFrameHeight,
                floor(visibleFrame.height - Self.screenVerticalMargin)
            )
            targetFrameSize.height = min(targetFrameSize.height, maxFrameHeight)
        }

        return targetFrameSize
    }

    private func clampWindowOriginToVisibleFrame(_ window: NSWindow, screen: NSScreen?) {
        guard let visibleFrame = (screen ?? window.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else {
            return
        }
        let frame = window.frame
        let maxX = max(visibleFrame.minX, visibleFrame.maxX - frame.width)
        let maxY = max(visibleFrame.minY, visibleFrame.maxY - frame.height)
        let clampedOrigin = NSPoint(
            x: min(max(frame.origin.x, visibleFrame.minX), maxX),
            y: min(max(frame.origin.y, visibleFrame.minY), maxY)
        )
        if abs(clampedOrigin.x - frame.origin.x) > 0.5 || abs(clampedOrigin.y - frame.origin.y) > 0.5 {
            window.setFrameOrigin(clampedOrigin)
        }
    }

    private func positionWindow(_ window: NSWindow, atTopLeft topLeft: NSPoint, screen: NSScreen? = nil) {
        let targetScreen = screen ?? self.screen(forSavedTopLeft: topLeft)
        var frameSize = window.frame.size

        if let visibleFrame = targetScreen?.visibleFrame {
            let maxFrameHeight = max(
                Self.minClampedFrameHeight,
                floor(visibleFrame.height - Self.screenVerticalMargin)
            )
            if frameSize.height > maxFrameHeight {
                frameSize.height = maxFrameHeight
                window.setFrame(NSRect(origin: window.frame.origin, size: frameSize), display: false)
            }
        }

        var origin = NSPoint(x: topLeft.x, y: topLeft.y - frameSize.height)

        if let visibleFrame = targetScreen?.visibleFrame {
            let maxX = max(visibleFrame.minX, visibleFrame.maxX - frameSize.width)
            let maxY = max(visibleFrame.minY, visibleFrame.maxY - frameSize.height)
            origin.x = min(max(origin.x, visibleFrame.minX), maxX)
            origin.y = min(max(origin.y, visibleFrame.minY), maxY)
        }

        window.setFrameOrigin(origin)
    }

    private func resizeWindow(for tab: SettingsTab, animated: Bool) {
        guard let window else { return }

        let targetScreen = window.screen ?? NSScreen.main ?? NSScreen.screens.first
        let targetFrameSize = clampedFrameSize(for: tab, on: window, screen: targetScreen)
        let currentFrame = window.frame

        let deltaHeight = targetFrameSize.height - currentFrame.height
        var newOrigin = NSPoint(
            x: currentFrame.origin.x,
            y: currentFrame.origin.y - deltaHeight
        )

        if let visibleFrame = targetScreen?.visibleFrame {
            let maxX = max(visibleFrame.minX, visibleFrame.maxX - targetFrameSize.width)
            let maxY = max(visibleFrame.minY, visibleFrame.maxY - targetFrameSize.height)
            newOrigin.x = min(max(newOrigin.x, visibleFrame.minX), maxX)
            newOrigin.y = min(max(newOrigin.y, visibleFrame.minY), maxY)
        }

        let newFrame = NSRect(origin: newOrigin, size: targetFrameSize)
        guard abs(currentFrame.origin.x - newFrame.origin.x) > 0.5
            || abs(currentFrame.origin.y - newFrame.origin.y) > 0.5
            || abs(currentFrame.width - newFrame.width) > 0.5
            || abs(currentFrame.height - newFrame.height) > 0.5
        else {
            return
        }

        let shouldAnimate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if shouldAnimate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().setFrame(newFrame, display: true)
            }
        } else {
            window.setFrame(newFrame, display: true)
        }
    }
}
