import AppKit
import LyriftCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: AppModel
    private var panelController: FloatingLyricsPanelController?
    private var settingsController: SettingsWindowController?
    private var menuBarLyricsController: MenuBarLyricsController?
    private var fullLyricsController: FullLyricsWindowController?
    private var onboardingController: OnboardingWindowController?
    private var localKeyMonitor: Any?

    override init() {
        let hotkeyService: any GlobalHotkeyControlling = CarbonGlobalHotkeyService()
        self.model = AppModel(hotkeyService: hotkeyService)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep Lyrift as a clean menu-bar accessory app even when run directly via `swift run`.
        NSApp.setActivationPolicy(.accessory)

        let panelController = FloatingLyricsPanelController(model: model)
        let settingsController = SettingsWindowController(model: model)
        let fullLyricsController = FullLyricsWindowController(model: model)
        let onboardingController = OnboardingWindowController(model: model)
        let menuBarLyricsController = MenuBarLyricsController(
            maxWidth: CGFloat(model.settings.menuBarLyricsMaxWidth),
            state: MenuBarLyricsState(
                isOverlayVisible: model.settings.isOverlayVisible,
                isClickThroughLocked: model.settings.isClickThroughLocked
            ),
            labels: MenuBarLyricsLabels(
                openFullLyrics: L10n.MenuBar.fullLyricsButton
            ),
            actions: MenuBarLyricsActions(
                onPrimaryClick: { [weak fullLyricsController] in
                    fullLyricsController?.show()
                },
                onToggleFloatingLyrics: { [weak model = self.model] in
                    model?.settings.isOverlayVisible.toggle()
                },
                onToggleClickThrough: { [weak model = self.model] in
                    model?.settings.isClickThroughLocked.toggle()
                },
                onOpenFullLyrics: { [weak fullLyricsController] in
                    fullLyricsController?.show()
                },
                onOpenPreferences: { [weak settingsController] in
                    settingsController?.show()
                },
                onQuit: {
                    NSApplication.shared.terminate(nil)
                }
            )
        )

        self.panelController = panelController
        self.settingsController = settingsController
        self.fullLyricsController = fullLyricsController
        self.onboardingController = onboardingController
        self.menuBarLyricsController = menuBarLyricsController

        panelController.isCursorDodgeEnabled = model.settings.fadeOnMouseHover
        panelController.setLightAppearance(FloatingLyricsView.isLightGlassSurface(for: model.settings))
        panelController.onCursorHoverDodgeChanged = { [weak model = self.model] dodging in
            model?.isCursorDodging = dodging
        }

        model.onSettingsChanged = { [weak self] settings in
            guard let self else { return }
            self.panelController?.isCursorDodgeEnabled = settings.fadeOnMouseHover
            self.panelController?.setLightAppearance(FloatingLyricsView.isLightGlassSurface(for: settings))
            self.panelController?.applyWindowSettings()
            self.syncMenuBarLyricsController()
        }
        model.onInteractionModeChanged = { [weak panelController] in
            panelController?.updateClickThrough()
        }
        model.onOverlayVisibilityNeeded = { [weak panelController] in
            panelController?.updateVisibility()
        }
        model.onResetOverlayPosition = { [weak panelController] in
            panelController?.resetToDefaultPosition()
        }
        model.onOpenSettings = { [weak settingsController] in
            settingsController?.show()
        }
        model.onOpenFullLyrics = { [weak fullLyricsController] in
            fullLyricsController?.show()
        }
        model.onOpenOnboarding = { [weak onboardingController] in
            onboardingController?.show()
        }
        model.onMenuBarLyricsChanged = { [weak self] in
            self?.syncMenuBarLyricsController()
        }

        syncMenuBarLyricsController()
        installLocalShortcutMonitor()
        model.start()

        let isRunningTests = NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if !isRunningTests && !model.settings.hasCompletedOnboarding {
            onboardingController.show()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        menuBarLyricsController?.tearDown()
        fullLyricsController?.tearDown()
        onboardingController?.tearDown()
        panelController?.tearDown()
        model.stop()
    }

    private func syncMenuBarLyricsController() {
        guard let menuBarLyricsController else { return }
        menuBarLyricsController.setEnabled(model.settings.showInMenuBar)
        menuBarLyricsController.setMaxWidth(CGFloat(model.settings.menuBarLyricsMaxWidth))
        menuBarLyricsController.update(text: model.currentMenuBarLyricText)
        menuBarLyricsController.updateState(
            MenuBarLyricsState(
                isOverlayVisible: model.settings.isOverlayVisible,
                isClickThroughLocked: model.settings.isClickThroughLocked
            )
        )
    }

    /// Handles standard macOS shortcuts (`⌘,`, `⌘+`, `⌘-`, `⌘0`, `⌘1`–`⌘3`, `⌘W`, `⌘Q`) reliably even
    /// in an `LSUIElement` accessory app where no top application menu bar is shown.
    private func installLocalShortcutMonitor() {
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Caps Lock and the keypad set flags of their own, which must not disable the shortcuts.
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            guard flags == .command || flags == [.command, .shift] else {
                return event
            }

            let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                switch chars {
                case "q" where flags == .command:
                    NSApplication.shared.terminate(nil)
                    return true
                case "," where flags == .command:
                    self.model.openSettingsWindow()
                    return true
                case "=", "+":
                    self.model.increaseFontSize()
                    return true
                case "-" where flags == .command:
                    self.model.decreaseFontSize()
                    return true
                case "0" where flags == .command:
                    self.model.resetFontSize()
                    return true
                case "1" where flags == .command:
                    if self.settingsController?.isKeyWindow == true {
                        self.settingsController?.selectTab(.appearance)
                        return true
                    }
                    return false
                case "2" where flags == .command:
                    if self.settingsController?.isKeyWindow == true {
                        self.settingsController?.selectTab(.overlay)
                        return true
                    }
                    return false
                case "3" where flags == .command:
                    if self.settingsController?.isKeyWindow == true {
                        self.settingsController?.selectTab(.general)
                        return true
                    }
                    return false
                case "w" where flags == .command:
                    if self.settingsController?.isKeyWindow == true {
                        self.settingsController?.close()
                        return true
                    }
                    if self.fullLyricsController?.isKeyWindow == true {
                        self.fullLyricsController?.close()
                        return true
                    }
                    if self.onboardingController?.isKeyWindow == true {
                        self.onboardingController?.close()
                        return true
                    }
                    return false
                default:
                    return false
                }
            }
            return handled ? nil : event
        }
    }
}

@main
struct LyriftApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    private var menuBarSymbolName: String {
        let model = appDelegate.model
        if model.isAutomationPermissionDenied {
            return "exclamationmark.triangle"
        }
        if case .available = model.updateState {
            return "arrow.down.circle"
        }
        return model.settings.isOverlayVisible ? "music.note.list" : "music.note"
    }

    private var menuBarAccessibilityValue: String {
        let model = appDelegate.model
        if model.isAutomationPermissionDenied {
            return L10n.MenuBar.permissionTitle
        }
        if case let .available(release) = model.updateState {
            return L10n.Update.availableStatus(release.tagName)
        }
        let playbackStatus: String
        if model.snapshot.isSpotifyRunning {
            switch model.snapshot.status {
            case .playing: playbackStatus = L10n.MenuBar.statusPlaying
            case .paused: playbackStatus = L10n.MenuBar.statusPaused
            case .stopped: playbackStatus = L10n.MenuBar.statusIdle
            }
        } else {
            playbackStatus = L10n.MenuBar.statusIdle
        }
        let visibilityStatus = model.settings.isOverlayVisible
            ? L10n.MenuBar.tileLyricsOn
            : L10n.MenuBar.tileLyricsOff
        return "\(playbackStatus) · \(visibilityStatus)"
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(model: appDelegate.model)
        } label: {
            Image(systemName: menuBarSymbolName)
                .accessibilityLabel("Lyrift")
                .accessibilityValue(menuBarAccessibilityValue)
        }
        .menuBarExtraStyle(.window)
    }
}
