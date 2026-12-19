import AppKit
import LyriftCore
import SwiftUI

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
            minHeight: 300,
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
        let isLightGlass = Self.isLightGlassSurface(for: model.settings)
        let pillMaxWidth = SettingsPreviewLyrics.previewPillMaxWidth(for: model.settings.maxOverlayWidth)
        let stageAnimation = reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy

        return ZStack {
            previewWallpaperBackdrop(previewWallpaper)

            SettingsPreviewLyrics(model: model)
                .padding(.horizontal, model.settings.backdropStyle == .frostedPill ? 20 : 14)
                .padding(.vertical, model.settings.backdropStyle == .frostedPill ? 10 : 6)
                .frame(maxWidth: pillMaxWidth)
                .background {
                    if model.settings.backdropStyle == .frostedPill {
                        LyriftGlassPillSurface(
                            opacity: model.settings.backdropOpacity,
                            cornerRadius: 16,
                            isInteractive: false,
                            blendingMode: .withinWindow,
                            isLightAppearance: isLightGlass
                        )
                        .shadow(
                            color: .black.opacity(
                                isLightGlass
                                    ? (previewWallpaper == .light ? 0.12 : 0.22)
                                    : (previewWallpaper == .light ? 0.14 : 0.28)
                            ),
                            radius: 14,
                            x: 0,
                            y: 6
                        )
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 30)
                .padding(.bottom, 12)
                .animation(stageAnimation, value: model.settings.backdropStyle)
                .animation(stageAnimation, value: model.settings.textEffect)
                .animation(stageAnimation, value: model.settings.showRomanization)
                .animation(stageAnimation, value: model.settings.enableKaraokeHighlight)
                .animation(stageAnimation, value: model.settings.maxOverlayWidth)
                .animation(stageAnimation, value: isLightGlass)
        }
        .frame(height: 172)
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
        .animation(stageAnimation, value: previewWallpaper)
    }

    private var stylePresetsSection: some View {
        let activePreset = model.settings.matchingStylePreset
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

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
                let roundedFontSize = Int(model.settings.fontSize.rounded())

                settingsRow(icon: "textformat.size", color: .cyan, title: L10n.Settings.size) {
                    LyriftStepperPill(
                        valueText: "\(roundedFontSize) pt",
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
                        .accessibilityHidden(true)
                    Slider(
                        value: $model.settings.fontSize,
                        in: AppSettings.minFontSize...AppSettings.maxFontSize,
                        step: 1
                    )
                    .accessibilityLabel(L10n.Settings.size)
                    .accessibilityValue("\(roundedFontSize) pt")
                    Text("A")
                        .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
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

            settingsRow(icon: "character.textbox", color: .cyan, title: L10n.Settings.showRomanization) {
                Toggle(L10n.Settings.showRomanization, isOn: $model.settings.showRomanization)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            settingsRow(icon: "wand.and.stars", color: .pink, title: L10n.Settings.karaokeHighlight) {
                Toggle(L10n.Settings.karaokeHighlight, isOn: $model.settings.enableKaraokeHighlight)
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
                let opacityPercent = Int((model.settings.backdropOpacity * 100).rounded())

                settingsRow(icon: "circle.lefthalf.filled", color: .gray, title: L10n.Settings.opacity) {
                    HStack(spacing: 10) {
                        Slider(
                            value: backdropOpacityBinding,
                            in: AppSettings.backdropOpacityRange
                        )
                        .frame(width: 155)
                        .accessibilityLabel(L10n.Settings.opacity)
                        .accessibilityValue("\(opacityPercent)%")

                        Text("\(opacityPercent)%")
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 42, alignment: .trailing)
                            .accessibilityHidden(true)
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
                let roundedWidth = Int(model.settings.maxOverlayWidth.rounded())

                HStack(spacing: 10) {
                    Slider(
                        value: $model.settings.maxOverlayWidth,
                        in: AppSettings.overlayWidthRange,
                        step: 20
                    )
                    .frame(width: 155)
                    .accessibilityLabel(L10n.Settings.maxWidth)
                    .accessibilityValue("\(roundedWidth) pt")

                    Text("\(roundedWidth) pt")
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .trailing)
                        .accessibilityHidden(true)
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
                    icon: "eye.slash.fill",
                    color: .indigo,
                    title: L10n.Settings.fadeOnHover,
                    subtitle: L10n.Settings.fadeOnHoverHint
                ) {
                    Toggle(L10n.Settings.fadeOnHover, isOn: $model.settings.fadeOnMouseHover)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                if model.settings.fadeOnMouseHover {
                    let hoverPercent = Int((model.settings.hoverFadeOpacity * 100).rounded())

                    settingsRow(
                        icon: "circle.lefthalf.filled",
                        color: .gray,
                        title: L10n.Settings.hoverOpacity
                    ) {
                        HStack(spacing: 10) {
                            Slider(
                                value: hoverFadeOpacityBinding,
                                in: AppSettings.hoverFadeOpacityRange
                            )
                            .frame(width: 155)
                            .accessibilityLabel(L10n.Settings.hoverOpacity)
                            .accessibilityValue("\(hoverPercent)%")

                            Text("\(hoverPercent)%")
                                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 42, alignment: .trailing)
                                .accessibilityHidden(true)
                        }
                    }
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
                    title: L10n.Settings.hideWhenPaused,
                    subtitle: model.settings.isClickThroughLocked ? nil : L10n.Settings.hideWhenPausedInactiveHint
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
                settingsRow(
                    icon: "menubar.rectangle",
                    color: .mint,
                    title: L10n.Settings.showInMenuBar
                ) {
                    Toggle(L10n.Settings.showInMenuBar, isOn: $model.settings.showInMenuBar)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                if model.settings.showInMenuBar {
                    let menuBarWidth = Int(model.settings.menuBarLyricsMaxWidth.rounded())

                    settingsRow(
                        icon: "arrow.left.and.right",
                        color: .blue,
                        title: L10n.Settings.menuBarMaxWidth
                    ) {
                        HStack(spacing: 10) {
                            Slider(
                                value: $model.settings.menuBarLyricsMaxWidth,
                                in: AppSettings.menuBarLyricsMaxWidthRange,
                                step: 10
                            )
                            .frame(width: 155)
                            .accessibilityLabel(L10n.Settings.menuBarMaxWidth)
                            .accessibilityValue("\(menuBarWidth) pt")

                            Text("\(menuBarWidth) pt")
                                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 48, alignment: .trailing)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: model.settings.fadeOnMouseHover)
        .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: model.settings.showInMenuBar)
    }

    // MARK: - Tab 3: General

    private var generalTab: some View {
        Form {
            Section(L10n.Settings.sectionSystem) {
                HStack(alignment: .center, spacing: 10) {
                    LyriftIconBadge(systemImage: "power", color: .green)

                    VStack(alignment: .leading, spacing: 2.5) {
                        Text(L10n.Settings.launchAtLogin)

                        if model.launchAtLoginStatus == .requiresApproval {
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
                        } else if let errorMessage = model.lastLaunchAtLoginError {
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if model.launchAtLoginStatus == .unavailable {
                            Text(L10n.Settings.launchAtLoginUnbundledHint)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer(minLength: 10)

                    Toggle(L10n.Settings.launchAtLogin, isOn: launchAtLoginBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .disabled(model.launchAtLoginStatus == .unavailable)
                }

                Button {
                    model.openOnboardingWindow()
                } label: {
                    HStack(spacing: 10) {
                        LyriftIconBadge(systemImage: "sparkles", color: .indigo)

                        Text(L10n.Onboarding.openGuide)
                            .foregroundStyle(.primary)

                        Spacer(minLength: 10)

                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
                    icon: "clock.arrow.2.circlepath",
                    color: .orange,
                    title: L10n.Settings.globalOffset,
                    subtitle: L10n.Settings.globalOffsetHint
                ) {
                    LyriftStepperPill(
                        valueText: Self.formattedGlobalOffset(model.settings.globalLyricsOffset),
                        tone: .adaptive,
                        minValueWidth: 46,
                        decrementHelp: L10n.Overlay.delayLyricsHelp,
                        resetHelp: L10n.Overlay.resetOffsetHelp,
                        incrementHelp: L10n.Overlay.advanceLyricsHelp,
                        isDecrementDisabled: model.settings.globalLyricsOffset <= AppSettings.globalLyricsOffsetRange.lowerBound,
                        isIncrementDisabled: model.settings.globalLyricsOffset >= AppSettings.globalLyricsOffsetRange.upperBound,
                        onDecrement: {
                            adjustGlobalOffset(by: -AppModel.offsetStep(for: NSEvent.modifierFlags))
                        },
                        onReset: {
                            model.settings.globalLyricsOffset = AppSettings.defaultGlobalLyricsOffset
                        },
                        onIncrement: {
                            adjustGlobalOffset(by: AppModel.offsetStep(for: NSEvent.modifierFlags))
                        }
                    )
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
                                .help(statusText)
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
                    let notes = release.plainTextNotes
                    VStack(alignment: .leading, spacing: 6) {
                        if !notes.isEmpty {
                            Text(notes)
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

            Section {
                settingsRow(
                    icon: "command.square.fill",
                    color: .indigo,
                    title: L10n.Settings.globalHotkeys,
                    subtitle: L10n.Settings.globalHotkeysHint
                ) {
                    Toggle(L10n.Settings.globalHotkeys, isOn: $model.settings.globalHotkeysEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                let hotkeysDimmed = !model.settings.globalHotkeysEnabled

                shortcutRow(
                    icon: "eye.fill",
                    color: .blue,
                    title: L10n.Settings.hotkeyToggleOverlay,
                    groups: [GlobalHotkeyAction.toggleOverlay.defaultShortcut.displaySymbols],
                    isDimmed: hotkeysDimmed
                )
                shortcutRow(
                    icon: "lock.fill",
                    color: .purple,
                    title: L10n.Settings.hotkeyToggleLock,
                    groups: [GlobalHotkeyAction.toggleClickThrough.defaultShortcut.displaySymbols],
                    isDimmed: hotkeysDimmed
                )
                shortcutRow(
                    icon: "clock.arrow.2.circlepath",
                    color: .orange,
                    title: L10n.Settings.hotkeyOffsetAdjust,
                    groups: [
                        GlobalHotkeyAction.decreaseOffset.defaultShortcut.displaySymbols,
                        GlobalHotkeyAction.increaseOffset.defaultShortcut.displaySymbols
                    ],
                    isDimmed: hotkeysDimmed
                )
                shortcutRow(
                    icon: "arrow.counterclockwise",
                    color: .teal,
                    title: L10n.Settings.hotkeyOffsetReset,
                    groups: [GlobalHotkeyAction.resetOffset.defaultShortcut.displaySymbols],
                    isDimmed: hotkeysDimmed
                )
                shortcutRow(
                    icon: "text.alignleft",
                    color: .pink,
                    title: L10n.Settings.hotkeyFullLyrics,
                    groups: [GlobalHotkeyAction.openFullLyrics.defaultShortcut.displaySymbols],
                    isDimmed: hotkeysDimmed
                )

                shortcutRow(
                    icon: "gearshape.fill",
                    color: .gray,
                    title: L10n.Settings.shortcutPreferences,
                    groups: [["⌘", ","]]
                )
                shortcutRow(
                    icon: "rectangle.3.group.fill",
                    color: .blue,
                    title: L10n.Settings.shortcutSettingsTabs,
                    groups: [["⌘", "1"], ["⌘", "3"]],
                    groupSeparator: "–"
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
                shortcutRow(
                    icon: "power",
                    color: .red,
                    title: L10n.Settings.shortcutQuitApp,
                    groups: [["⌘", "Q"]]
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
        .onAppear {
            model.refreshLaunchAtLoginStatus()
        }
    }

    /// Whole percents without a slider `step`, which would draw a tick mark for each of them. A coarser
    /// step could not return to the presets' values.
    private var backdropOpacityBinding: Binding<Double> {
        Binding(
            get: { model.settings.backdropOpacity },
            set: { model.settings.backdropOpacity = ($0 * 100).rounded() / 100 }
        )
    }

    private var hoverFadeOpacityBinding: Binding<Double> {
        Binding(
            get: { model.settings.hoverFadeOpacity },
            set: { model.settings.hoverFadeOpacity = ($0 * 100).rounded() / 100 }
        )
    }

    private func adjustGlobalOffset(by delta: Double) {
        let updated = ((model.settings.globalLyricsOffset + delta) * 100).rounded() / 100
        model.settings.globalLyricsOffset = min(
            AppSettings.globalLyricsOffsetRange.upperBound,
            max(AppSettings.globalLyricsOffsetRange.lowerBound, updated)
        )
    }

    static func formattedGlobalOffset(_ offset: Double) -> String {
        if abs(offset) < 0.005 { return "0.0s" }
        let tenths = (offset * 10).rounded() / 10
        if abs(offset - tenths) < 0.005 {
            return String(format: "%+.1fs", tenths)
        }
        return String(format: "%+.2fs", offset)
    }

    /// Uses the exact same Rec. 709 luminance rule as the live floating overlay so light-glass
    /// presets render authentically on the Settings preview stage.
    static func isLightGlassSurface(for settings: AppSettings) -> Bool {
        settings.backdropStyle == .frostedPill && settings.primaryColor.relativeLuminance < 0.42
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

    static func resolvedPreviewRomanizationLine(
        settings: AppSettings,
        currentFrame: SyncedLyricsFrame
    ) -> String? {
        guard settings.showRomanization else { return nil }
        let hasLiveLyric = currentFrame.currentLine.map {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } ?? false

        if hasLiveLyric {
            let trimmed = currentFrame.currentLine?.romanization?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? trimmed : nil
        }

        return L10n.Settings.previewSampleRomanization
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

        // The primary line shows the sample text then; pairing it with a real line would mix two songs.
        guard hasLiveLyric else { return L10n.Settings.previewSampleSecondary }

        if settings.showTranslation,
           let translation = currentFrame.currentLine?.translation,
           !translation.isEmpty
        {
            return translation
        }
        if let next = currentFrame.nextLine?.text, !next.isEmpty {
            return next
        }
        return nil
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
                        .fixedSize(horizontal: false, vertical: true)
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
        groups: [[String]],
        groupSeparator: String = "/",
        isDimmed: Bool = false
    ) -> some View {
        let accessibleShortcut = groups
            .map { $0.joined(separator: " ") }
            .joined(separator: " \(groupSeparator) ")

        return settingsRow(icon: icon, color: color, title: title) {
            HStack(spacing: 5) {
                ForEach(Array(groups.enumerated()), id: \.offset) { groupIndex, keys in
                    if groupIndex > 0 {
                        Text(groupSeparator)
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
        .opacity(isDimmed ? 0.48 : 1.0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(accessibleShortcut)
    }
}
