import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var panelController: FloatingLyricsPanelController?
    private var settingsController: SettingsWindowController?
    private var localKeyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep Lyrift as a clean menu-bar accessory app even when run directly via `swift run`.
        NSApp.setActivationPolicy(.accessory)

        let panelController = FloatingLyricsPanelController(model: model)
        let settingsController = SettingsWindowController(model: model)
        self.panelController = panelController
        self.settingsController = settingsController

        model.onSettingsChanged = { [weak panelController] _ in
            panelController?.applyWindowSettings()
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

        installLocalShortcutMonitor()
        model.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        panelController?.tearDown()
        model.stop()
    }

    /// Handles standard macOS shortcuts (`⌘,`, `⌘+`, `⌘-`, `⌘0`, `⌘1`–`⌘3`, `⌘W`) reliably even in an
    /// `LSUIElement` accessory app where no top application menu bar is shown.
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

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(model: appDelegate.model)
        } label: {
            Image(systemName: appDelegate.model.settings.isOverlayVisible ? "music.note.list" : "music.note")
                .accessibilityLabel("Lyrift")
        }
        .menuBarExtraStyle(.window)
    }
}
