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

    /// Handles standard macOS shortcuts (`⌘,`, `⌘+`, `⌘-`, `⌘0`, `⌘W`) reliably even in an
    /// `LSUIElement` accessory app where no top application menu bar is shown.
    private func installLocalShortcutMonitor() {
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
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
                case "w" where flags == .command:
                    if self.model.isSettingsWindowOpen {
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
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("偏好设置…") {
                    appDelegate.model.openSettingsWindow()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .toolbar) {
                Button("放大歌词") {
                    appDelegate.model.increaseFontSize()
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("缩小歌词") {
                    appDelegate.model.decreaseFontSize()
                }
                .keyboardShortcut("-", modifiers: .command)

                Button("重置字号") {
                    appDelegate.model.resetFontSize()
                }
                .keyboardShortcut("0", modifiers: .command)
            }
        }
    }
}
