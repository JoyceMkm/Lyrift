import AppKit
import LyriftCore
import SwiftUI

private enum SettingsTab: String, CaseIterable, Identifiable {
    case appearance
    case general

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appearance: return L10n.Settings.tabAppearance
        case .general: return L10n.Settings.tabGeneral
        }
    }

    var icon: String {
        switch self {
        case .appearance: return "textformat"
        case .general: return "slider.horizontal.3"
        }
    }
}

struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var selectedTab: SettingsTab = .appearance

    private var primaryColorBinding: Binding<Color> {
        Binding(
            get: { Color(rgba: model.settings.primaryColor) },
            set: { newValue in
                model.settings.primaryColor = newValue.toRGBAColor(fallback: model.settings.primaryColor)
            }
        )
    }

    private var secondaryColorBinding: Binding<Color> {
        Binding(
            get: { Color(rgba: model.settings.secondaryColor) },
            set: { newValue in
                model.settings.secondaryColor = newValue.toRGBAColor(fallback: model.settings.secondaryColor)
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider()

            Group {
                switch selectedTab {
                case .appearance:
                    appearanceTab
                case .general:
                    generalTab
                }
            }
        }
        .frame(width: 460, height: 530)
        .task {
            await model.refreshCacheCount()
        }
    }

    private var tabBar: some View {
        HStack(spacing: 6) {
            ForEach(SettingsTab.allCases) { tab in
                let active = selectedTab == tab
                Button {
                    selectedTab = tab
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 12, weight: .medium))
                        Text(tab.title)
                            .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                    }
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(active ? Color.primary.opacity(0.09) : Color.clear)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 9)
    }

    private var appearanceTab: some View {
        Form {
            Section {
                previewBanner
            }

            Section(L10n.Settings.sectionTypography) {
                Picker(L10n.Settings.font, selection: $model.settings.fontFamily) {
                    ForEach(LyricsFontFamily.allCases) { family in
                        Text(family.title).tag(family)
                    }
                }

                Picker(L10n.Settings.weight, selection: $model.settings.fontWeight) {
                    ForEach(LyricsFontWeight.allCases) { weight in
                        Text(weight.title).tag(weight)
                    }
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(L10n.Settings.size)
                        Spacer()
                        HStack(spacing: 5) {
                            Button("A-") { model.decreaseFontSize() }
                                .controlSize(.mini)
                            Text("\(Int(model.settings.fontSize)) pt")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 40)
                            Button("A+") { model.increaseFontSize() }
                                .controlSize(.mini)
                        }
                    }
                    Slider(
                        value: $model.settings.fontSize,
                        in: AppSettings.minFontSize...AppSettings.maxFontSize,
                        step: 1
                    )
                }
            }

            Section(L10n.Settings.sectionColorsAndStyle) {
                HStack {
                    Text(L10n.Settings.primaryLyric)
                    Spacer()
                    HStack(spacing: 8) {
                        ForEach(AccentColorPreset.allCases) { preset in
                            let selected = model.settings.primaryColor == preset.rgba
                            Button {
                                model.settings.primaryColor = preset.rgba
                            } label: {
                                Circle()
                                    .fill(Color(rgba: preset.rgba))
                                    .frame(width: 18, height: 18)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(
                                                selected ? Color.accentColor : Color.primary.opacity(0.22),
                                                lineWidth: selected ? 2.2 : 1
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(preset.title)
                        }

                        ColorPicker("", selection: primaryColorBinding, supportsOpacity: true)
                            .labelsHidden()
                    }
                }

                ColorPicker(L10n.Settings.secondaryLyric, selection: secondaryColorBinding, supportsOpacity: true)

                Picker(L10n.Settings.lines, selection: $model.settings.displayMode) {
                    ForEach(LyricsDisplayMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Picker(L10n.Settings.backdrop, selection: $model.settings.backdropStyle) {
                    ForEach(BackdropStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)

                Picker(L10n.Settings.textEffect, selection: $model.settings.textEffect) {
                    ForEach(TextEffectStyle.allCases) { effect in
                        Text(effect.title).tag(effect)
                    }
                }
                .pickerStyle(.segmented)

                Toggle(L10n.Settings.showTranslation, isOn: $model.settings.showTranslation)

                if model.settings.backdropStyle == .frostedPill {
                    HStack(spacing: 12) {
                        Text(L10n.Settings.opacity)
                        Slider(value: $model.settings.backdropOpacity, in: 0.2...0.95, step: 0.05)
                        Text("\(Int(model.settings.backdropOpacity * 100))%")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, alignment: .trailing)
                    }
                }

                HStack(spacing: 12) {
                    Text(L10n.Settings.maxWidth)
                    Slider(value: $model.settings.maxOverlayWidth, in: 420...1400, step: 20)
                    Text("\(Int(model.settings.maxOverlayWidth))")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var generalTab: some View {
        Form {
            Section(L10n.Settings.sectionWindow) {
                Toggle(isOn: $model.settings.isClickThroughLocked) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L10n.Settings.clickThrough)
                        Text(L10n.Settings.clickThroughHint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle(L10n.Settings.showOverFullscreen, isOn: $model.settings.showOverFullscreen)
                Toggle(L10n.Settings.hideWhenPaused, isOn: $model.settings.hideWhenPaused)

                HStack {
                    Text(L10n.Settings.windowPosition)
                    Spacer()
                    Button(L10n.Settings.center) { model.resetOverlayPosition() }
                        .controlSize(.small)
                }
            }

            Section(L10n.Settings.sectionLyrics) {
                Picker(L10n.Settings.lyricsSource, selection: $model.settings.providerPreference) {
                    ForEach(ProviderPreference.allCases) { pref in
                        Text(pref.title).tag(pref)
                    }
                }

                HStack {
                    Text(L10n.Settings.localCache)
                    Spacer()
                    Text(L10n.Settings.cachedTrackCount(model.cachedTrackCount))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button(L10n.Settings.clear) { model.clearLyricsCache() }
                        .controlSize(.small)
                }
            }

            Section(L10n.Settings.sectionUpdates) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.Settings.version(model.currentVersion.description))
                        if let statusText = updateStatusSubtitle {
                            Text(statusText)
                                .font(.caption)
                                .foregroundStyle(isUpdateError ? Color.red : Color.secondary)
                        }
                    }
                    Spacer()
                    updateActionButton
                }

                if case let .installing(_, stage) = model.updateState {
                    VStack(alignment: .leading, spacing: 4) {
                        if case let .downloading(progress) = stage {
                            ProgressView(value: progress)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }

                if case let .available(release) = model.updateState {
                    HStack {
                        if !release.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(release.notes.trimmingCharacters(in: .whitespacesAndNewlines))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button(L10n.Update.viewReleasePageButton) {
                            model.openReleasePage(release.htmlURL)
                        }
                        .controlSize(.small)
                        .buttonStyle(.link)
                    }
                }

                Toggle(L10n.Settings.autoCheckUpdates, isOn: $model.settings.autoCheckUpdates)
            }

            Section(L10n.Settings.sectionShortcuts) {
                shortcutRow(title: L10n.Settings.shortcutPreferences, keys: ["⌘", ","])
                shortcutRow(title: L10n.Settings.shortcutFontSize, keys: ["⌘+", "⌘-", "⌘0"])
                shortcutRow(title: L10n.Settings.shortcutTemporaryDrag, keys: [L10n.Settings.shortcutHoldOption])
            }
        }
        .formStyle(.grouped)
    }

    private var previewPrimaryLine: String {
        if let line = model.currentFrame.currentLine?.text,
           !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return line
        }
        return L10n.Settings.previewSamplePrimary
    }

    private var previewSecondaryLine: String? {
        Self.resolvedPreviewSecondaryLine(
            settings: model.settings,
            currentFrame: model.currentFrame
        )
    }

    /// Mirrors `FloatingLyricsView` secondary-line semantics so `.singleLine` + `showTranslation`
    /// without an actual translation never falsely displays `nextLine`.
    static func resolvedPreviewSecondaryLine(
        settings: AppSettings,
        currentFrame: SyncedLyricsFrame
    ) -> String? {
        let hasLiveLyric = currentFrame.currentLine.map {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } ?? false

        if settings.displayMode == .singleLine {
            guard settings.showTranslation else { return nil }
            if let translation = currentFrame.currentLine?.translation, !translation.isEmpty {
                return translation
            }
            if hasLiveLyric {
                return nil
            }
            return L10n.Settings.previewSampleTranslation
        }

        if settings.showTranslation,
           let translation = currentFrame.currentLine?.translation,
           !translation.isEmpty
        {
            return translation
        }
        if let next = currentFrame.nextLine?.text, !next.isEmpty {
            return next
        }
        if hasLiveLyric {
            return nil
        }
        return L10n.Settings.previewSampleSecondary
    }

    private var previewBanner: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.13, green: 0.15, blue: 0.21),
                    Color(red: 0.19, green: 0.16, blue: 0.24)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            VStack(spacing: 3) {
                Text(previewPrimaryLine)
                    .font(.lyriftFont(
                        family: model.settings.fontFamily,
                        size: CGFloat(min(28, model.settings.fontSize)),
                        weight: model.settings.fontWeight
                    ))
                    .foregroundStyle(Color(rgba: model.settings.primaryColor))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .lyricsTextEffect(model.settings.textEffect, isSecondary: false)

                if let secondary = previewSecondaryLine, !secondary.isEmpty {
                    Text(secondary)
                        .font(.lyriftFont(
                            family: model.settings.fontFamily,
                            size: CGFloat(min(17, max(12, model.settings.fontSize * 0.62))),
                            weight: .medium
                        ))
                        .foregroundStyle(Color(rgba: model.settings.secondaryColor))
                        .lineLimit(1)
                        .lyricsTextEffect(model.settings.textEffect, isSecondary: true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background {
                if model.settings.backdropStyle == .frostedPill {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.black.opacity(model.settings.backdropOpacity * 0.52))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                        )
                }
            }
            .padding(10)
        }
        .frame(height: 84)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
    }

    @ViewBuilder
    private var updateActionButton: some View {
        switch model.updateState {
        case .checking:
            ProgressView()
                .controlSize(.small)
        case .available(let release):
            if release.canAutoInstall {
                Button(L10n.Update.updateAndRestartButton) {
                    model.installUpdate(release)
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            } else {
                Button(L10n.Update.openReleasePageButton) {
                    model.openReleasePage(release.htmlURL)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        case .installing:
            Text(L10n.Update.updatingStatus)
                .font(.caption)
                .foregroundStyle(.secondary)
        case .idle, .upToDate, .failed:
            Button(L10n.Update.checkForUpdatesButton) {
                model.checkForUpdates(silent: false)
            }
            .controlSize(.small)
        }
    }

    private var isUpdateError: Bool {
        if case .failed = model.updateState { return true }
        return false
    }

    private var updateStatusSubtitle: String? {
        switch model.updateState {
        case .idle:
            return nil
        case .checking:
            return L10n.Update.checkingStatus
        case .upToDate(let latest):
            return L10n.Update.upToDateStatus(latest)
        case .available(let release):
            return L10n.Update.availableStatus(release.tagName)
        case .installing(_, let stage):
            switch stage {
            case .downloading(let p): return L10n.Update.stageDownloading(Int((p * 100).rounded()))
            case .verifying: return L10n.Update.stageVerifying
            case .mounting: return L10n.Update.stageMounting
            case .preparingSwap: return L10n.Update.stagePreparingSwap
            case .readyToRelaunch: return L10n.Update.stageReadyToRelaunch
            }
        case .failed(let message):
            return message
        }
    }

    private func shortcutRow(title: String, keys: [String]) -> some View {
        HStack {
            Text(title)
            Spacer()
            HStack(spacing: 4) {
                ForEach(keys, id: \.self) { key in
                    Text(key)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.primary.opacity(0.07))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
                        )
                }
            }
        }
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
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
        model.isSettingsWindowOpen = true

        if let window {
            window.title = L10n.Settings.windowTitle
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingController(rootView: SettingsView(model: model))
        let window = NSWindow(contentViewController: hosting)
        window.title = L10n.Settings.windowTitle
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        model.isSettingsWindowOpen = false
    }
}
