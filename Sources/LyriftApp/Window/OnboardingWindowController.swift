import AppKit
import LyriftCore
import SwiftUI

// MARK: - First-Run Onboarding Window Controller

/// Lazy-created, zero-idle-RAM first-run welcome sheet guiding users through Spotify Automation,
/// Hover + ⌥ interaction, global shortcuts, and Launch at Login.
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    static let windowSize = NSSize(width: 440, height: 460)

    private let model: AppModel
    private var window: NSWindow?

    var isKeyWindow: Bool {
        window?.isKeyWindow ?? false
    }

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    func show() {
        model.refreshLaunchAtLoginStatus()

        if let window {
            window.title = L10n.Onboarding.windowTitle
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingController(
            rootView: OnboardingView(
                model: model,
                onFinish: { [weak self] in
                    self?.completeAndClose()
                }
            )
        )
        hosting.sizingOptions = []

        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.tabbingMode = .disallowed
        window.title = L10n.Onboarding.windowTitle
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        // Keep false under Swift ARC so `close()` never over-releases; we release `self.window`
        // and detach `contentViewController` in `windowWillClose(_:)` for 0 RAM when closed.
        window.isReleasedWhenClosed = false
        window.delegate = self

        window.setContentSize(Self.windowSize)
        window.center()

        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func tearDown() {
        guard let window else { return }
        window.delegate = nil
        window.contentViewController = nil
        window.orderOut(nil)
        self.window = nil
    }

    private func completeAndClose() {
        model.completeOnboarding()
        close()
    }

    // MARK: - NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        model.refreshLaunchAtLoginStatus()
    }

    func windowWillClose(_ notification: Notification) {
        // Closing via titlebar close button also completes onboarding so it never nags twice.
        if !model.settings.hasCompletedOnboarding {
            model.completeOnboarding()
        }

        let closingWindow = (notification.object as? NSWindow) ?? window
        if let closingWindow {
            closingWindow.delegate = nil
            closingWindow.contentViewController = nil
        }
        if closingWindow == nil || closingWindow === self.window {
            self.window = nil
        }
    }
}

// MARK: - Onboarding View

private struct OnboardingView: View {
    let model: AppModel
    let onFinish: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { model.isLaunchAtLoginEnabled },
            set: { model.setLaunchAtLogin($0) }
        )
    }

    var body: some View {
        ZStack {
            LyriftVisualEffectView(
                material: .underWindowBackground,
                blendingMode: .behindWindow,
                state: .active,
                isEmphasized: false,
                allowsWindowDrag: true
            )
            .ignoresSafeArea()

            VStack(spacing: 10) {
                heroHeader
                    .padding(.top, 8)

                VStack(spacing: 7) {
                    permissionStepCard
                    hoverStepCard
                    hotkeyStepCard
                }

                launchAtLoginRow

                Spacer(minLength: 2)

                getStartedButton
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 15)
        }
        .frame(
            width: OnboardingWindowController.windowSize.width,
            height: OnboardingWindowController.windowSize.height
        )
    }

    // MARK: - Hero Header

    private var heroHeader: some View {
        VStack(spacing: 5) {
            ZStack {
                let emblemShape = RoundedRectangle(cornerRadius: 11, style: .continuous)
                emblemShape
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor, Color.indigo],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                emblemShape
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.30), .clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
                emblemShape
                    .strokeBorder(Color.white.opacity(0.32), lineWidth: 0.75)

                Image(systemName: "music.note.list")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.18), radius: 1, x: 0, y: 0.5)
            }
            .frame(width: 38, height: 38)
            .shadow(color: Color.accentColor.opacity(colorScheme == .dark ? 0.34 : 0.22), radius: 8, x: 0, y: 3)
            .accessibilityHidden(true)

            Text(L10n.Onboarding.windowTitle)
                .font(.system(size: 18, weight: .bold))
                .tracking(-0.2)
                .foregroundStyle(.primary)

            Text(L10n.Onboarding.subtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Feature & Setup Cards

    private var permissionStepCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 10) {
                LyriftIconBadge(
                    systemImage: "music.note.house.fill",
                    color: .green,
                    size: 28,
                    cornerRadius: 7,
                    symbolSize: 13
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.Onboarding.stepPermissionTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(L10n.Onboarding.stepPermissionDesc)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !model.isAutomationPermissionDenied {
                    connectedStatusPill
                }
            }

            if model.isAutomationPermissionDenied {
                HStack(spacing: 8) {
                    Button {
                        model.openAutomationSettings()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "gearshape")
                                .font(.system(size: 10, weight: .semibold))
                            Text(L10n.MenuBar.openSystemSettings)
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(
                        MenuBarPillButtonStyle(
                            tint: .accentColor,
                            isEmphasized: true,
                            horizontalPadding: 10,
                            verticalPadding: 4,
                            pressedScale: 0.95
                        )
                    )

                    Button {
                        model.retryAutomationPermission()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10, weight: .semibold))
                            Text(L10n.Onboarding.permissionCheckButton)
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(.primary)
                    }
                    .buttonStyle(
                        MenuBarPillButtonStyle(
                            tint: nil,
                            isEmphasized: false,
                            horizontalPadding: 10,
                            verticalPadding: 4,
                            pressedScale: 0.95
                        )
                    )

                    Spacer(minLength: 0)
                }
                .padding(.leading, 38)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .lyriftCardSurface(
            cornerRadius: 11,
            tint: model.isAutomationPermissionDenied ? .orange : nil
        )
    }

    private var connectedStatusPill: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 10.5, weight: .semibold))
            Text(L10n.Onboarding.permissionConnected)
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(Color.green)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(
            Capsule(style: .continuous)
                .fill(Color.green.opacity(colorScheme == .dark ? 0.18 : 0.12))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.green.opacity(0.32), lineWidth: 0.5)
        )
        .fixedSize()
    }

    private var hoverStepCard: some View {
        HStack(alignment: .center, spacing: 10) {
            LyriftIconBadge(
                systemImage: "cursorarrow.click.2",
                color: .indigo,
                size: 28,
                cornerRadius: 7,
                symbolSize: 13
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.Onboarding.stepHoverTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(L10n.Onboarding.stepHoverDesc)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .lyriftCardSurface(cornerRadius: 11)
    }

    private var hotkeyStepCard: some View {
        HStack(alignment: .center, spacing: 10) {
            LyriftIconBadge(
                systemImage: "command",
                color: .orange,
                size: 28,
                cornerRadius: 7,
                symbolSize: 13
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.Onboarding.stepHotkeyTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(L10n.Onboarding.stepHotkeyDesc)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 3) {
                ForEach(GlobalHotkeyAction.toggleOverlay.defaultShortcut.displaySymbols, id: \.self) { symbol in
                    KeycapBadge(text: symbol)
                }
            }
            .fixedSize()
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .lyriftCardSurface(cornerRadius: 11)
    }

    // MARK: - Launch at Login & Primary CTA

    private var launchAtLoginRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                LyriftIconBadge(
                    systemImage: "power.circle.fill",
                    color: .blue,
                    size: 22,
                    cornerRadius: 6,
                    symbolSize: 11
                )

                Text(L10n.Settings.launchAtLogin)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)

                Spacer()

                Toggle("", isOn: launchAtLoginBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(model.launchAtLoginStatus == .unavailable)
                    .accessibilityLabel(L10n.Settings.launchAtLogin)
            }

            if model.launchAtLoginStatus == .requiresApproval {
                HStack(spacing: 6) {
                    Text(L10n.Settings.launchAtLoginRequiresApproval)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                    Spacer()
                    Button(L10n.Settings.openLoginItems) {
                        model.openLoginItemsSettings()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 10.5, weight: .medium))
                }
                .padding(.leading, 32)
            } else if model.launchAtLoginStatus == .unavailable {
                Text(L10n.Settings.launchAtLoginUnbundledHint)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 32)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7.5)
        .lyriftCardSurface(cornerRadius: 11)
    }

    private var getStartedButton: some View {
        Button(action: onFinish) {
            Text(L10n.Onboarding.getStartedButton)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.accentColor.opacity(0.95), Color.accentColor],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
                )
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.defaultAction)
        .shadow(color: Color.accentColor.opacity(colorScheme == .dark ? 0.30 : 0.20), radius: 6, x: 0, y: 2)
    }
}
