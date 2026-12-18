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

    var preferredContentHeight: CGFloat {
        switch self {
        case .appearance: return 600
        case .overlay: return 440
        case .general: return 500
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

// MARK: - Preview Stage Wallpaper

private enum PreviewWallpaper: String, CaseIterable, Identifiable {
    case dark
    case light
    case aurora
    case studio

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dark: return L10n.Settings.wallpaperDark
        case .light: return L10n.Settings.wallpaperLight
        case .aurora: return L10n.Settings.wallpaperAurora
        case .studio: return L10n.Settings.wallpaperStudio
        }
    }
}

// MARK: - Main Settings View

@MainActor
struct SettingsView: View {
    @Bindable var model: AppModel
    var navigationState: SettingsNavigationState

    @State private var previewWallpaper: PreviewWallpaper = .dark
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        model: AppModel,
        navigationState: SettingsNavigationState = SettingsNavigationState()
    ) {
        self.model = model
        self.navigationState = navigationState
    }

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

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { model.isLaunchAtLoginEnabled },
            set: { enabled in
                model.setLaunchAtLogin(enabled)
            }
        )
    }

    private var closeWindowShortcutTitle: String {
        L10n.Settings.shortcutCloseWindow
    }

    var body: some View {
        Group {
            switch navigationState.selectedTab {
            case .appearance:
                appearanceTab
            case .overlay:
                overlayTab
            case .general:
                generalTab
            }
        }
        .frame(
            minWidth: SettingsWindowController.windowWidth,
            maxWidth: .infinity,
            minHeight: 360,
            maxHeight: .infinity
        )
        .task {
            await model.refreshCacheCount()
        }
    }

    // MARK: - Tab 1: Appearance

    private var appearanceTab: some View {
        VStack(spacing: 0) {
            previewStageCanvas
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 12)

            Divider()

            Form {
                stylePresetsSection
                typographySection
                colorsAndSurfaceSection
            }
            .formStyle(.grouped)
        }
    }

    private var previewStageCanvas: some View {
        let stageShape = RoundedRectangle(cornerRadius: 13, style: .continuous)

        return ZStack {
            previewWallpaperBackdrop(previewWallpaper)

            SettingsPreviewLyrics(model: model)
            .padding(.horizontal, model.settings.backdropStyle == .frostedPill ? 20 : 14)
            .padding(.vertical, model.settings.backdropStyle == .frostedPill ? 10 : 6)
            .background {
                if model.settings.backdropStyle == .frostedPill {
                    LyriftGlassPillSurface(
                        opacity: model.settings.backdropOpacity,
                        cornerRadius: 16,
                        isInteractive: false,
                        blendingMode: .withinWindow
                    )
                    .shadow(
                        color: .black.opacity(previewWallpaper == .light ? 0.14 : 0.28),
                        radius: 14,
                        x: 0,
                        y: 6
                    )
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 26)
            .padding(.bottom, 10)
            .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: model.settings.backdropStyle)
            .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: model.settings.textEffect)
        }
        .frame(height: 144)
        .overlay(alignment: .topTrailing) {
            LyriftSegmentedPill(
                options: PreviewWallpaper.allCases,
                selection: $previewWallpaper,
                tone: .lightOnDark,
                compact: true,
                label: { $0.title }
            )
            .background(
                Capsule(style: .continuous)
                    .fill(Color.black.opacity(previewWallpaper == .light ? 0.36 : 0.28))
            )
            .padding(9)
        }
        .clipShape(stageShape)
        .overlay(
            stageShape.strokeBorder(
                Color.primary.opacity(previewWallpaper == .light ? 0.14 : 0.16),
                lineWidth: 0.75
            )
        )
        .shadow(color: .black.opacity(0.08), radius: 6, x: 0, y: 2)
        .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: previewWallpaper)
    }

    @ViewBuilder
    private func previewWallpaperBackdrop(_ wallpaper: PreviewWallpaper) -> some View {
        switch wallpaper {
        case .dark:
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.10, green: 0.12, blue: 0.19),
                        Color(red: 0.14, green: 0.13, blue: 0.22),
                        Color(red: 0.09, green: 0.14, blue: 0.20)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color(red: 0.34, green: 0.44, blue: 0.88).opacity(0.32), .clear],
                    center: .topLeading,
                    startRadius: 8,
                    endRadius: 210
                )
                RadialGradient(
                    colors: [Color(red: 0.68, green: 0.32, blue: 0.62).opacity(0.24), .clear],
                    center: .bottomTrailing,
                    startRadius: 6,
                    endRadius: 190
                )
            }

        case .light:
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.86, green: 0.91, blue: 0.98),
                        Color(red: 0.95, green: 0.94, blue: 0.96),
                        Color(red: 0.91, green: 0.95, blue: 0.99)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color(red: 1.0, green: 0.90, blue: 0.78).opacity(0.55), .clear],
                    center: .topTrailing,
                    startRadius: 10,
                    endRadius: 210
                )
                RadialGradient(
                    colors: [Color(red: 0.62, green: 0.78, blue: 0.98).opacity(0.40), .clear],
                    center: .bottomLeading,
                    startRadius: 10,
                    endRadius: 200
                )
            }

        case .aurora:
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.14, green: 0.11, blue: 0.34),
                        Color(red: 0.25, green: 0.16, blue: 0.48),
                        Color(red: 0.12, green: 0.28, blue: 0.42)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color(red: 0.96, green: 0.36, blue: 0.62).opacity(0.55), .clear],
                    center: UnitPoint(x: 0.22, y: 0.32),
                    startRadius: 8,
                    endRadius: 185
                )
                RadialGradient(
                    colors: [Color(red: 0.20, green: 0.82, blue: 0.78).opacity(0.48), .clear],
                    center: UnitPoint(x: 0.80, y: 0.74),
                    startRadius: 8,
                    endRadius: 185
                )
                RadialGradient(
                    colors: [Color(red: 1.0, green: 0.68, blue: 0.32).opacity(0.32), .clear],
                    center: UnitPoint(x: 0.74, y: 0.18),
                    startRadius: 6,
                    endRadius: 140
                )
            }

        case .studio:
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.04, green: 0.045, blue: 0.06),
                        Color(red: 0.075, green: 0.08, blue: 0.10)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                RadialGradient(
                    colors: [Color.white.opacity(0.06), .clear],
                    center: .top,
                    startRadius: 4,
                    endRadius: 190
                )
            }
        }
    }

    private var stylePresetsSection: some View {
        let activePreset = model.settings.matchingStylePreset
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 5)

        return Section {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(LyricsStylePreset.allCases) { preset in
                    StylePresetCard(
                        preset: preset,
                        isSelected: activePreset == preset
                    ) {
                        withAnimation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy) {
                            model.applyStylePreset(preset)
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        } header: {
            HStack(spacing: 6) {
                Text(L10n.Presets.sectionTitle)

                if activePreset == nil {
                    Text(L10n.Presets.custom)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.primary.opacity(0.07))
                        )
                }

                Spacer()

                Button {
                    withAnimation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy) {
                        model.restoreDefaultAppearance()
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(L10n.Presets.restoreDefaults)
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.lyriftTactile(shape: .capsule, tone: .adaptive, horizontalPadding: 7, verticalPadding: 2.5))
            }
        }
    }

    private var typographySection: some View {
        Section(L10n.Settings.sectionTypography) {
            settingsRow(icon: "textformat", color: .blue, title: L10n.Settings.font) {
                HStack(spacing: 8) {
                    Text("Aa")
                        .font(.lyriftFont(family: model.settings.fontFamily, size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24)
                        .accessibilityHidden(true)

                    Picker(L10n.Settings.font, selection: $model.settings.fontFamily) {
                        ForEach(LyricsFontFamily.allCases) { family in
                            Text(family.title)
                                .font(.lyriftFont(family: family, size: 13, weight: .medium))
                                .tag(family)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }

            settingsRow(icon: "bold", color: .indigo, title: L10n.Settings.weight) {
                LyriftSegmentedPill(
                    options: LyricsFontWeight.allCases,
                    selection: $model.settings.fontWeight,
                    tone: .adaptive,
                    compact: true,
                    label: { $0.title }
                )
            }

            VStack(alignment: .leading, spacing: 8) {
                settingsRow(icon: "textformat.size", color: .cyan, title: L10n.Settings.size) {
                    LyriftStepperPill(
                        valueText: "\(Int(model.settings.fontSize)) pt",
                        tone: .adaptive,
                        minValueWidth: 44,
                        decrementHelp: L10n.Overlay.decreaseFontSizeHelp,
                        resetHelp: L10n.MenuBar.resetFontSizeHelp,
                        incrementHelp: L10n.Overlay.increaseFontSizeHelp,
                        isDecrementDisabled: model.settings.fontSize <= AppSettings.minFontSize,
                        isIncrementDisabled: model.settings.fontSize >= AppSettings.maxFontSize,
                        onDecrement: { model.decreaseFontSize() },
                        onReset: { model.resetFontSize() },
                        onIncrement: { model.increaseFontSize() }
                    )
                }

                HStack(spacing: 8) {
                    Text("A")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.tertiary)
                    Slider(
                        value: $model.settings.fontSize,
                        in: AppSettings.minFontSize...AppSettings.maxFontSize,
                        step: 1
                    )
                    .accessibilityLabel(L10n.Settings.size)
                    .accessibilityValue("\(Int(model.settings.fontSize)) pt")
                    Text("A")
                        .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                .padding(.leading, 32)
            }
            .padding(.vertical, 1)
        }
    }

    private var colorsAndSurfaceSection: some View {
        Section(L10n.Settings.sectionColorsAndStyle) {
            settingsRow(icon: "paintpalette.fill", color: .pink, title: L10n.Settings.primaryLyric) {
                HStack(spacing: 8) {
                    ForEach(AccentColorPreset.allCases) { preset in
                        ColorSwatchButton(
                            preset: preset,
                            isSelected: model.settings.primaryColor.isApproximatelyEqual(to: preset.rgba)
                        ) {
                            withAnimation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy) {
                                model.settings.primaryColor = preset.rgba
                            }
                        }
                    }

                    Rectangle()
                        .fill(Color.primary.opacity(0.12))
                        .frame(width: 0.75, height: 14)

                    ColorPicker(L10n.Settings.primaryLyric, selection: primaryColorBinding, supportsOpacity: true)
                        .labelsHidden()
                }
            }

            settingsRow(icon: "swatchpalette.fill", color: .purple, title: L10n.Settings.secondaryLyric) {
                ColorPicker(L10n.Settings.secondaryLyric, selection: secondaryColorBinding, supportsOpacity: true)
                    .labelsHidden()
            }

            settingsRow(icon: "text.aligncenter", color: .teal, title: L10n.Settings.lines) {
                LyriftSegmentedPill(
                    options: LyricsDisplayMode.allCases,
                    selection: $model.settings.displayMode,
                    tone: .adaptive,
                    compact: true,
                    label: { $0.title }
                )
            }

            settingsRow(icon: "character.book.closed.fill", color: .mint, title: L10n.Settings.showTranslation) {
                Toggle(L10n.Settings.showTranslation, isOn: $model.settings.showTranslation)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            settingsRow(icon: "square.on.square.dashed", color: .blue, title: L10n.Settings.backdrop) {
                LyriftSegmentedPill(
                    options: BackdropStyle.allCases,
                    selection: $model.settings.backdropStyle,
                    tone: .adaptive,
                    compact: true,
                    label: { $0.title }
                )
            }

            if model.settings.backdropStyle == .frostedPill {
                settingsRow(icon: "circle.lefthalf.filled", color: .gray, title: L10n.Settings.opacity) {
                    HStack(spacing: 10) {
                        Slider(
                            value: $model.settings.backdropOpacity,
                            in: AppSettings.backdropOpacityRange,
                            step: 0.05
                        )
                        .frame(width: 155)
                        .accessibilityLabel(L10n.Settings.opacity)
                        .accessibilityValue("\(Int((model.settings.backdropOpacity * 100).rounded()))%")

                        Text("\(Int((model.settings.backdropOpacity * 100).rounded()))%")
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 42, alignment: .trailing)
                    }
                }
            }

            settingsRow(icon: "shadow", color: .orange, title: L10n.Settings.textEffect) {
                LyriftSegmentedPill(
                    options: TextEffectStyle.allCases,
                    selection: $model.settings.textEffect,
                    tone: .adaptive,
                    compact: true,
                    label: { $0.title }
                )
            }

            settingsRow(icon: "arrow.left.and.right", color: .indigo, title: L10n.Settings.maxWidth) {
                HStack(spacing: 10) {
                    Slider(
                        value: $model.settings.maxOverlayWidth,
                        in: AppSettings.overlayWidthRange,
                        step: 20
                    )
                    .frame(width: 155)
                    .accessibilityLabel(L10n.Settings.maxWidth)
                    .accessibilityValue("\(Int(model.settings.maxOverlayWidth)) pt")

                    Text("\(Int(model.settings.maxOverlayWidth)) pt")
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .trailing)
                }
            }
        }
    }

    // MARK: - Tab 2: Overlay

    private var overlayTab: some View {
        Form {
            Section(L10n.Settings.sectionWindow) {
                settingsRow(
                    icon: "cursorarrow.click.2",
                    color: .blue,
                    title: L10n.Settings.clickThrough,
                    subtitle: L10n.Settings.clickThroughHint
                ) {
                    Toggle(L10n.Settings.clickThrough, isOn: $model.settings.isClickThroughLocked)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                settingsRow(
                    icon: "arrow.up.left.and.arrow.down.right",
                    color: .purple,
                    title: L10n.Settings.showOverFullscreen
                ) {
                    Toggle(L10n.Settings.showOverFullscreen, isOn: $model.settings.showOverFullscreen)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                settingsRow(
                    icon: "pause.circle.fill",
                    color: .orange,
                    title: L10n.Settings.hideWhenPaused
                ) {
                    Toggle(L10n.Settings.hideWhenPaused, isOn: $model.settings.hideWhenPaused)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                settingsRow(
                    icon: "scope",
                    color: .teal,
                    title: L10n.Settings.windowPosition
                ) {
                    Button(L10n.Settings.center) {
                        model.resetOverlayPosition()
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }
            }

            Section {
                shortcutRow(
                    icon: "gearshape.fill",
                    color: .gray,
                    title: L10n.Settings.shortcutPreferences,
                    groups: [["⌘", ","]]
                )
                shortcutRow(
                    icon: "textformat.size",
                    color: .cyan,
                    title: L10n.Settings.shortcutFontSize,
                    groups: [["⌘+"], ["⌘-"], ["⌘0"]]
                )
                shortcutRow(
                    icon: "hand.draw.fill",
                    color: .indigo,
                    title: L10n.Settings.shortcutTemporaryDrag,
                    groups: [[L10n.Settings.shortcutHoldOption]]
                )
                shortcutRow(
                    icon: "xmark.circle.fill",
                    color: .red,
                    title: closeWindowShortcutTitle,
                    groups: [["⌘", "W"]]
                )
            } header: {
                Text(L10n.Settings.sectionShortcuts)
            } footer: {
                Text(L10n.Settings.shortcutsFocusedNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Tab 3: General

    private var generalTab: some View {
        Form {
            Section(L10n.Settings.sectionSystem) {
                HStack(alignment: .center, spacing: 10) {
                    LyriftIconBadge(systemImage: "power", color: .green)

                    VStack(alignment: .leading, spacing: 2.5) {
                        Text(L10n.Settings.launchAtLogin)

                        if let errorMessage = model.lastLaunchAtLoginError {
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if model.launchAtLoginStatus == .unavailable {
                            Text(L10n.Settings.launchAtLoginUnbundledHint)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if model.launchAtLoginStatus == .requiresApproval {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L10n.Settings.launchAtLoginRequiresApproval)
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                                Button {
                                    model.openLoginItemsSettings()
                                } label: {
                                    HStack(spacing: 3) {
                                        Text(L10n.Settings.openLoginItems)
                                        Image(systemName: "arrow.up.right")
                                            .font(.system(size: 9, weight: .semibold))
                                    }
                                    .font(.caption)
                                }
                                .buttonStyle(.link)
                            }
                        }
                    }

                    Spacer(minLength: 10)

                    Toggle(L10n.Settings.launchAtLogin, isOn: launchAtLoginBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .disabled(model.launchAtLoginStatus == .unavailable)
                }
            }

            Section {
                settingsRow(
                    icon: "music.note.list",
                    color: .pink,
                    title: L10n.Settings.lyricsSource
                ) {
                    Picker(L10n.Settings.lyricsSource, selection: $model.settings.providerPreference) {
                        ForEach(ProviderPreference.allCases) { pref in
                            Text(pref.title).tag(pref)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }

                settingsRow(
                    icon: "internaldrive.fill",
                    color: .blue,
                    title: L10n.Settings.localCache
                ) {
                    HStack(spacing: 8) {
                        Text(L10n.Settings.cachedTrackCount(model.cachedTrackCount))
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color.primary.opacity(0.06))
                            )

                        Button(L10n.Settings.clear) {
                            model.clearLyricsCache()
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                        .disabled(model.cachedTrackCount == 0)
                    }
                }
            } header: {
                Text(L10n.Settings.sectionLyrics)
            } footer: {
                Text(L10n.Settings.offsetsPreservedNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(L10n.Settings.sectionAboutUpdate) {
                HStack(alignment: .center, spacing: 12) {
                    appIconView

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("Lyrift")
                                .font(.system(size: 14, weight: .semibold))

                            Text("v\(model.currentVersion.description)")
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(Color.primary.opacity(0.07))
                                )
                        }

                        if let statusText = updateStatusSubtitle {
                            Text(statusText)
                                .font(.caption)
                                .foregroundStyle(updateStatusColor)
                                .lineLimit(2)
                        }
                    }

                    Spacer(minLength: 8)

                    updateActionButton
                }
                .padding(.vertical, 3)

                if case let .installing(_, stage) = model.updateState {
                    VStack(alignment: .leading, spacing: 5) {
                        if case let .downloading(progress) = stage {
                            ProgressView(value: progress)
                                .progressViewStyle(.linear)
                        } else {
                            ProgressView()
                                .progressViewStyle(.linear)
                        }
                    }
                    .padding(.vertical, 2)
                }

                if case let .available(release) = model.updateState {
                    let trimmedNotes = release.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                    VStack(alignment: .leading, spacing: 6) {
                        if !trimmedNotes.isEmpty {
                            Text(trimmedNotes)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(4)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        HStack {
                            Spacer()
                            Button {
                                model.openReleasePage(release.htmlURL)
                            } label: {
                                HStack(spacing: 4) {
                                    Text(L10n.Update.viewReleasePageButton)
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 9.5, weight: .semibold))
                                }
                                .font(.caption)
                            }
                            .buttonStyle(.link)
                        }
                    }
                    .padding(10)
                    .lyriftCardSurface(cornerRadius: 8, tint: .accentColor)
                }

                settingsRow(
                    icon: "arrow.triangle.2.circlepath",
                    color: .blue,
                    title: L10n.Settings.autoCheckUpdates
                ) {
                    Toggle(L10n.Settings.autoCheckUpdates, isOn: $model.settings.autoCheckUpdates)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            model.refreshLaunchAtLoginStatus()
        }
    }

    private var appIconView: some View {
        let iconImage = NSApp?.applicationIconImage
            ?? NSImage(systemSymbolName: "music.note.list", accessibilityDescription: "Lyrift")
            ?? NSImage()

        return Image(nsImage: iconImage)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: 42, height: 42)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.16), radius: 4, x: 0, y: 2)
            .accessibilityHidden(true)
    }

    // MARK: - Preview Line Semantics (Tested Compatibility Surface)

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

    // MARK: - Update Helpers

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
            Button(L10n.Settings.checkNow) {
                model.checkForUpdates(silent: false)
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
        }
    }

    private var updateStatusColor: Color {
        switch model.updateState {
        case .failed:
            return .red
        case .available:
            return .accentColor
        case .upToDate:
            return .green
        case .idle, .checking, .installing:
            return .secondary
        }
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

    // MARK: - Row Builders

    private func settingsRow<Trailing: View>(
        icon: String,
        color: Color,
        title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            LyriftIconBadge(systemImage: icon, color: color)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 10)

            trailing()
        }
    }

    private func shortcutRow(
        icon: String,
        color: Color,
        title: String,
        groups: [[String]]
    ) -> some View {
        settingsRow(icon: icon, color: color, title: title) {
            HStack(spacing: 5) {
                ForEach(Array(groups.enumerated()), id: \.offset) { groupIndex, keys in
                    if groupIndex > 0 {
                        Text("/")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.tertiary)
                    }
                    HStack(spacing: 3) {
                        ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                            KeycapBadge(text: key)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Style Preset Mini Card

private struct StylePresetCard: View {
    let preset: LyricsStylePreset
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var previewGradient: LinearGradient {
        switch preset {
        case .frostedGlass:
            return LinearGradient(
                colors: [Color(red: 0.16, green: 0.20, blue: 0.34), Color(red: 0.26, green: 0.22, blue: 0.38)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .cinemaSubtitle:
            return LinearGradient(
                colors: [Color(red: 0.12, green: 0.14, blue: 0.19), Color(red: 0.24, green: 0.22, blue: 0.20)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .minimalFloat:
            return LinearGradient(
                colors: [Color(red: 0.18, green: 0.26, blue: 0.36), Color(red: 0.28, green: 0.35, blue: 0.45)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .warmVinyl:
            return LinearGradient(
                colors: [Color(red: 0.22, green: 0.14, blue: 0.11), Color(red: 0.34, green: 0.20, blue: 0.13)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .coolMist:
            return LinearGradient(
                colors: [Color(red: 0.12, green: 0.24, blue: 0.35), Color(red: 0.20, green: 0.34, blue: 0.46)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    var body: some View {
        let swatchShape = RoundedRectangle(cornerRadius: 9, style: .continuous)

        Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    previewGradient

                    VStack(spacing: 2.5) {
                        Text("Aa")
                            .font(.lyriftFont(
                                family: preset.fontFamily,
                                size: 15,
                                weight: preset.fontWeight
                            ))
                            .foregroundStyle(Color(rgba: preset.primaryColor))
                            .lyriftTextEffect(preset.textEffect, isSecondary: false)

                        Capsule(style: .continuous)
                            .fill(Color(rgba: preset.secondaryColor))
                            .frame(width: 24, height: 2.5)
                    }
                    .padding(.horizontal, preset.backdropStyle == .frostedPill ? 10 : 4)
                    .padding(.vertical, preset.backdropStyle == .frostedPill ? 5 : 2)
                    .background {
                        if preset.backdropStyle == .frostedPill {
                            let miniPill = RoundedRectangle(cornerRadius: 7, style: .continuous)
                            ZStack {
                                miniPill.fill(Color.black.opacity(preset.backdropOpacity * 0.56))
                                miniPill.fill(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.16), .clear],
                                        startPoint: .top,
                                        endPoint: .center
                                    )
                                )
                            }
                            .overlay(
                                miniPill.strokeBorder(Color.white.opacity(0.28), lineWidth: 0.6)
                            )
                        }
                    }
                }
                .frame(height: 46)
                .clipShape(swatchShape)
                .overlay(
                    swatchShape.strokeBorder(
                        isSelected
                            ? Color.accentColor
                            : (isHovered ? Color.primary.opacity(0.26) : Color.primary.opacity(0.12)),
                        lineWidth: isSelected ? 2 : 0.75
                    )
                )
                .overlay(alignment: .topTrailing) {
                    if isSelected {
                        ZStack {
                            Circle()
                                .fill(Color.accentColor)
                            Image(systemName: "checkmark")
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundStyle(.white)
                        }
                        .frame(width: 14, height: 14)
                        .shadow(color: .black.opacity(0.22), radius: 2, x: 0, y: 1)
                        .padding(4)
                        .transition(.scale.combined(with: .opacity))
                    }
                }

                Text(preset.title)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.lyriftTactile(shape: .rounded(10), tone: .adaptive, pressedScale: 0.96))
        .onHover { hovering in
            withAnimation(LyriftMotion.micro) {
                isHovered = hovering
            }
        }
        .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: isSelected)
        .help(preset.subtitle)
    }
}

// MARK: - Circular Color Swatch Button

/// Live lyric text for the appearance preview. It lives in its own view so that a lyric line change
/// re-renders only this text, not the whole appearance tab with its form controls.
private struct SettingsPreviewLyrics: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 3.5) {
            Text(previewPrimaryLine)
                .font(.lyriftFont(
                    family: model.settings.fontFamily,
                    size: CGFloat(min(32, model.settings.fontSize)),
                    weight: model.settings.fontWeight
                ))
                .foregroundStyle(Color(rgba: model.settings.primaryColor))
                .lineLimit(1)
                .minimumScaleFactor(0.68)
                .lyriftTextEffect(model.settings.textEffect, isSecondary: false)

            if let secondary = previewSecondaryLine, !secondary.isEmpty {
                Text(secondary)
                    .font(.lyriftFont(
                        family: model.settings.fontFamily,
                        size: CGFloat(min(18, max(11.5, model.settings.fontSize * 0.62))),
                        weight: .medium
                    ))
                    .foregroundStyle(Color(rgba: model.settings.secondaryColor))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .lyriftTextEffect(model.settings.textEffect, isSecondary: true)
            }
        }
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
        SettingsView.resolvedPreviewSecondaryLine(
            settings: model.settings,
            currentFrame: model.currentFrame
        )
    }
}

private struct ColorSwatchButton: View {
    let preset: AccentColorPreset
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                if isSelected {
                    Circle()
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .frame(width: 24, height: 24)
                }

                Circle()
                    .fill(Color(rgba: preset.rgba))
                    .frame(width: 20, height: 20)
                    .overlay(
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.35), .clear],
                                    startPoint: .top,
                                    endPoint: .center
                                )
                            )
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isSelected
                                    ? Color.white.opacity(0.85)
                                    : (isHovered ? Color.primary.opacity(0.36) : Color.primary.opacity(0.18)),
                                lineWidth: isSelected ? 1.2 : 0.75
                            )
                    )
                    .shadow(color: .black.opacity(0.14), radius: 2, x: 0, y: 1)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.72))
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: 24, height: 24)
            .scaleEffect(isHovered && !isSelected && !reduceMotion ? 1.07 : 1.0)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(LyriftMotion.micro) {
                isHovered = hovering
            }
        }
        .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: isSelected)
        .help(preset.title)
        .accessibilityLabel(preset.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Physical macOS Keycap Badge

private struct KeycapBadge: View {
    let text: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5.5, style: .continuous)

        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(.primary.opacity(0.82))
            .padding(.horizontal, 6.5)
            .frame(minWidth: 22, minHeight: 21)
            .background {
                ZStack {
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                    shape.fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.16), Color.black.opacity(0.04)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            }
            .overlay(
                shape.strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.75)
            )
            .shadow(color: .black.opacity(0.15), radius: 0.6, x: 0, y: 1)
    }
}

// MARK: - Native Toolbar Preferences Window Controller

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    static let windowWidth: CGFloat = 520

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
        // Opening the window refreshes Launch at Login status via `AppModel.isSettingsWindowOpen`.
        model.isSettingsWindowOpen = true

        if let window {
            refreshToolbarAppearance(on: window)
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

        let initialSize = NSSize(
            width: Self.windowWidth,
            height: navigationState.selectedTab.preferredContentHeight
        )
        window.setContentSize(initialSize)

        if let savedTopLeft = lastWindowTopLeft {
            positionWindow(window, atTopLeft: savedTopLeft)
        } else {
            window.center()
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
        model.isSettingsWindowOpen = false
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
                    item.toolTip = tab.title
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
        item.toolTip = tab.title
        item.image = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: tab.title)
        item.target = self
        item.action = #selector(handleToolbarSelection(_:))
        return item
    }

    // MARK: - Top-Left-Anchored Window Positioning & Resizing

    private func positionWindow(_ window: NSWindow, atTopLeft topLeft: NSPoint) {
        let frameSize = window.frame.size
        var origin = NSPoint(x: topLeft.x, y: topLeft.y - frameSize.height)

        let targetScreen = NSScreen.screens.first(where: { screen in
            screen.frame.contains(NSPoint(x: topLeft.x + 20, y: topLeft.y - 20))
        }) ?? NSScreen.main ?? NSScreen.screens.first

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

        let targetContentSize = NSSize(width: Self.windowWidth, height: tab.preferredContentHeight)
        let targetFrameSize = window.frameRect(
            forContentRect: NSRect(origin: .zero, size: targetContentSize)
        ).size
        let currentFrame = window.frame

        guard abs(currentFrame.width - targetFrameSize.width) > 0.5
            || abs(currentFrame.height - targetFrameSize.height) > 0.5
        else {
            return
        }

        let deltaHeight = targetFrameSize.height - currentFrame.height
        var newOrigin = NSPoint(
            x: currentFrame.origin.x,
            y: currentFrame.origin.y - deltaHeight
        )

        if let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame,
           newOrigin.y < visibleFrame.minY
        {
            newOrigin.y = min(visibleFrame.maxY - targetFrameSize.height, visibleFrame.minY + 12)
        }

        let newFrame = NSRect(origin: newOrigin, size: targetFrameSize)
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
