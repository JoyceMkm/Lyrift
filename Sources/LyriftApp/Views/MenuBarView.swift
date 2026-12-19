import AppKit
import LyriftCore
import SwiftUI

struct MenuBarView: View {
    @Bindable var model: AppModel

    // Internal rather than `private` only because the section extensions in
    // `MenuBarView+*.swift` read them; nothing outside the menu bar view touches them.
    @State var isPopoverVisible = false
    @State var isLyricsPickerExpanded = false
    @State var pickerQuery = ""
    @State var lastSubmittedPickerQuery = ""
    @State var highlightedCandidateIndex: Int?
    /// Counts picker openings, so a choice made in an earlier one does not close a later one.
    @State var pickerSession = 0
    @FocusState var isPickerFieldFocused: Bool
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    /// Explicit so the view state above stays out of the memberwise initializer.
    init(model: AppModel) {
        self.model = model
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow

            if case let .available(release) = model.updateState {
                updateAvailableBanner(release)
                    .transition(bannerTransition)
            } else if case let .installing(_, stage) = model.updateState {
                updateProgressBanner(stage)
                    .transition(bannerTransition)
            } else if case let .failed(message) = model.updateState {
                updateFailedBanner(message)
                    .transition(bannerTransition)
            }

            if model.isAutomationPermissionDenied {
                permissionBanner
                    .transition(bannerTransition)
            } else if let errorMessage = model.lastBridgeError {
                bridgeErrorBanner(errorMessage)
                    .transition(bannerTransition)
            }

            nowPlayingCard

            if isLyricsPickerExpanded && canSearchLyrics {
                lyricsPickerCard
                    .transition(bannerTransition)
            }

            if case let .failed(message) = model.lyricsState, model.snapshot.track != nil {
                lyricsFailedBanner(message)
                    .transition(bannerTransition)
            } else if case .notFound = model.lyricsState,
                      model.snapshot.track != nil,
                      !isLyricsPickerExpanded
            {
                lyricsNotFoundBanner
                    .transition(bannerTransition)
            }

            quickTilesRow

            tuningCard

            sectionDivider

            footerRow
        }
        .padding(14)
        .frame(width: 316)
        .environment(\.isMenuBarPopoverVisible, isPopoverVisible)
        .background {
            LyriftWindowVisibilityObserver { visible in
                if isPopoverVisible != visible {
                    isPopoverVisible = visible
                }
            }
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: layoutAnimationKey)
        .onChange(of: isPopoverVisible) { _, visible in
            if !visible {
                resetPickerStateOnPopoverHide()
            }
        }
        .onChange(of: model.snapshot.track?.cacheKey) { _, _ in
            if isLyricsPickerExpanded {
                isLyricsPickerExpanded = false
            }
            if highlightedCandidateIndex != nil {
                highlightedCandidateIndex = nil
            }
            if !pickerQuery.isEmpty {
                pickerQuery = ""
            }
            if !lastSubmittedPickerQuery.isEmpty {
                lastSubmittedPickerQuery = ""
            }
        }
    }

    // MARK: - 1. Header Bar

    private var headerRow: some View {
        HStack(spacing: 8) {
            Text("Lyrift")
                .font(.system(size: 13.5, weight: .semibold))
                .tracking(-0.15)

            statusBadge

            Spacer(minLength: 6)

            HStack(spacing: 4) {
                headerUpdateButton
                headerSettingsButton
            }
        }
    }

    private var statusBadge: some View {
        HStack(spacing: 4.5) {
            if isPlaying {
                AnimatedEqualizerBars(
                    isPlaying: true,
                    color: statusColor,
                    size: 10,
                    isActive: isPopoverVisible
                )
            } else {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6, height: 6)
            }

            Text(statusLabel)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(statusTextColor)
                .lineLimit(1)
        }
        .padding(.horizontal, 7.5)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(statusBadgeTint.opacity(colorScheme == .dark ? 0.16 : 0.11))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(statusBadgeTint.opacity(colorScheme == .dark ? 0.28 : 0.22), lineWidth: 0.5)
        )
        .animation(LyriftMotion.micro, value: playbackStatusKind)
    }

    private var headerUpdateButton: some View {
        Button {
            model.checkForUpdates(silent: false)
        } label: {
            ZStack(alignment: .topTrailing) {
                if case .checking = model.updateState, isPopoverVisible {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.62)
                        .frame(width: 24, height: 24)
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(hasAvailableUpdate ? Color.accentColor : Color.secondary)
                        .frame(width: 24, height: 24)
                }

                if hasAvailableUpdate {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 5.5, height: 5.5)
                        .overlay(
                            Circle()
                                .strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 0.75)
                        )
                        .offset(x: -2.5, y: 2.5)
                } else if case .upToDate = model.updateState {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 5, height: 5)
                        .overlay(
                            Circle()
                                .strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 0.75)
                        )
                        .offset(x: -2.5, y: 2.5)
                }
            }
        }
        .buttonStyle(.lyriftTactile(shape: .circle, tone: .adaptive, pressedScale: 0.92))
        .disabled(isUpdateActionBusy)
        .help(updateButtonHelp)
        .accessibilityLabel(updateButtonHelp)
    }

    private var headerSettingsButton: some View {
        Button {
            model.openSettingsWindow()
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.lyriftTactile(shape: .circle, tone: .adaptive, pressedScale: 0.92))
        .keyboardShortcut(",", modifiers: .command)
        .help(L10n.MenuBar.openSettingsHelp)
        .accessibilityLabel(L10n.MenuBar.openSettingsHelp)
    }

    // MARK: - 3. Control Center Quick Tiles

    private var quickTilesRow: some View {
        HStack(spacing: 8) {
            ControlCenterTile(
                systemImage: model.settings.isOverlayVisible ? "eye.fill" : "eye.slash.fill",
                title: L10n.MenuBar.tileLyricsVisible,
                subtitle: model.settings.isOverlayVisible
                    ? L10n.MenuBar.tileLyricsOn
                    : L10n.MenuBar.tileLyricsOff,
                tone: model.settings.isOverlayVisible ? .accent(.accentColor) : .neutral,
                helpText: model.settings.isOverlayVisible
                    ? L10n.MenuBar.hideOverlayHelp
                    : L10n.MenuBar.showOverlayHelp
            ) {
                withAnimation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy) {
                    model.settings.isOverlayVisible.toggle()
                }
            }

            ControlCenterTile(
                systemImage: model.settings.isClickThroughLocked ? "lock.fill" : "lock.open.fill",
                title: L10n.MenuBar.tileClickThrough,
                subtitle: model.settings.isClickThroughLocked
                    ? L10n.MenuBar.tileLocked
                    : L10n.MenuBar.tileUnlocked,
                tone: model.settings.isClickThroughLocked ? .subtleTint(.indigo) : .accent(.orange),
                helpText: model.settings.isClickThroughLocked
                    ? L10n.MenuBar.holdOptionToDrag
                    : L10n.Overlay.lockClickThroughHelp
            ) {
                withAnimation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy) {
                    model.settings.isClickThroughLocked.toggle()
                }
            }
        }
    }

    // MARK: - 4. Unified Tuning Card

    private var tuningCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showTimingOffsetRow {
                let canAdjustOffset = model.canAdjustTimingOffsetInUI

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        LyriftIconBadge(systemImage: "clock.arrow.2.circlepath", color: .indigo)
                            .opacity(canAdjustOffset ? 1.0 : 0.55)

                        Text(L10n.MenuBar.syncOffset)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(canAdjustOffset ? Color.primary : Color.secondary)
                            .lineLimit(1)

                        Spacer(minLength: 6)

                        LyriftStepperPill(
                            valueText: LyricsFormatting.formattedOffset(model.userOffset),
                            tone: .adaptive,
                            minValueWidth: 44,
                            decrementHelp: L10n.Overlay.delayLyricsHelp,
                            resetHelp: L10n.MenuBar.resetOffsetHelp,
                            incrementHelp: L10n.Overlay.advanceLyricsHelp,
                            isEnabled: canAdjustOffset,
                            isDecrementDisabled: !canAdjustOffset || model.userOffset <= -15,
                            isIncrementDisabled: !canAdjustOffset || model.userOffset >= 15,
                            onDecrement: { model.adjustOffset(by: -AppModel.offsetStep(for: NSEvent.modifierFlags)) },
                            onReset: { model.resetOffset() },
                            onIncrement: { model.adjustOffset(by: AppModel.offsetStep(for: NSEvent.modifierFlags)) }
                        )
                    }

                    if let mismatchSeconds = syncedDurationMismatchSeconds {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.circle")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.orange)
                                .accessibilityHidden(true)

                            Text(L10n.MenuBar.durationMismatchWarning(mismatchSeconds))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(colorScheme == .dark ? Color.orange.opacity(0.92) : Color.orange)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .padding(.leading, 30)
                        .accessibilityElement(children: .combine)
                        .transition(bannerTransition)
                    }
                }
                .transition(bannerTransition)

                cardHairlineDivider
            }

            HStack(spacing: 8) {
                LyriftIconBadge(systemImage: "textformat.size", color: .purple)

                Text(L10n.MenuBar.fontSize)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)

                Spacer(minLength: 6)

                LyriftStepperPill(
                    valueText: "\(Int(model.settings.fontSize.rounded())) pt",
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

            cardHairlineDivider

            HStack(spacing: 8) {
                LyriftSegmentedPill(
                    options: LyricsDisplayMode.allCases,
                    selection: $model.settings.displayMode,
                    tone: .adaptive,
                    compact: true
                ) { mode in
                    mode.title
                }

                Spacer(minLength: 4)

                translationTogglePill
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .lyriftCardSurface(cornerRadius: 11)
    }

    private var translationTogglePill: some View {
        let isOn = model.settings.showTranslation
        let lacksTranslation = model.lyricsState.document.map { !$0.hasTranslation } ?? false
        let helpText = lacksTranslation
            ? "\(L10n.Settings.showTranslation) · \(L10n.MenuBar.translationUnavailable)"
            : L10n.Settings.showTranslation

        return Button {
            withAnimation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy) {
                model.settings.showTranslation.toggle()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isOn ? "character.book.closed.fill" : "character.book.closed")
                    .font(.system(size: 10, weight: .semibold))
                Text(L10n.MenuBar.translationShort)
                    .font(.system(size: 10.5, weight: isOn ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
            .opacity(lacksTranslation ? 0.68 : 1.0)
            .frame(height: 20)
        }
        .buttonStyle(
            MenuBarPillButtonStyle(
                tint: isOn ? .accentColor : nil,
                isEmphasized: isOn && !lacksTranslation,
                horizontalPadding: 9,
                verticalPadding: 2,
                pressedScale: 0.95
            )
        )
        .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: isOn)
        .help(helpText)
        .accessibilityLabel(L10n.Settings.showTranslation)
        .accessibilityValue(isOn ? L10n.MenuBar.tileLyricsOn : L10n.MenuBar.tileLyricsOff)
        .accessibilityHint(lacksTranslation ? L10n.MenuBar.translationUnavailable : "")
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: - 6. Footer Action Bar

    private var footerRow: some View {
        HStack(spacing: 4) {
            Button {
                model.openFullLyricsWindow()
            } label: {
                HStack(spacing: 4.5) {
                    Image(systemName: "text.quote")
                        .font(.system(size: 11, weight: .medium))
                    Text(L10n.MenuBar.fullLyricsButton)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(.primary)
            }
            .buttonStyle(
                .lyriftTactile(
                    shape: .capsule,
                    tone: .adaptive,
                    pressedScale: 0.95,
                    horizontalPadding: 8,
                    verticalPadding: 4.5
                )
            )
            .help(L10n.MenuBar.fullLyricsButton)

            Spacer(minLength: 4)

            Button {
                model.resetOverlayPosition()
            } label: {
                HStack(spacing: 4.5) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 11, weight: .medium))
                    Text(L10n.MenuBar.centerOverlay)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(.primary)
            }
            .buttonStyle(
                .lyriftTactile(
                    shape: .capsule,
                    tone: .adaptive,
                    pressedScale: 0.95,
                    horizontalPadding: 8,
                    verticalPadding: 4.5
                )
            )

            Spacer(minLength: 4)

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                HStack(spacing: 4.5) {
                    Image(systemName: "power")
                        .font(.system(size: 11, weight: .medium))
                    Text(L10n.MenuBar.quit)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(
                .lyriftTactile(
                    shape: .capsule,
                    tone: .adaptive,
                    pressedScale: 0.95,
                    horizontalPadding: 8,
                    verticalPadding: 4.5
                )
            )
            .keyboardShortcut("q", modifiers: .command)
        }
    }

    // MARK: - Helpers & Derived State

    private var sectionDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.5)
    }

    var cardHairlineDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.07))
            .frame(height: 0.5)
    }

    private var bannerTransition: AnyTransition {
        .opacity.combined(with: .scale(scale: 0.98))
    }

    var canSearchLyrics: Bool {
        model.snapshot.track != nil && model.lyricsState != .notApplicable
    }

    private var isLyricsNotFoundBannerVisible: Bool {
        if case .notFound = model.lyricsState {
            return model.snapshot.track != nil && !isLyricsPickerExpanded
        }
        return false
    }

    private var showTimingOffsetRow: Bool {
        model.snapshot.track != nil && model.lyricsState != .notApplicable
    }

    private var syncedDurationMismatchSeconds: Int? {
        guard let track = model.snapshot.track,
              let doc = model.lyricsState.document,
              doc.kind == .synced,
              let mismatch = doc.durationMismatch(against: track.duration),
              mismatch > 4
        else {
            return nil
        }
        return Int(mismatch.rounded())
    }

    var isPlaying: Bool {
        model.snapshot.isSpotifyRunning && model.snapshot.status == .playing
    }

    var isLyricsFailed: Bool {
        if case .failed = model.lyricsState { return true }
        return false
    }

    private var hasAvailableUpdate: Bool {
        if case .available = model.updateState { return true }
        return false
    }

    private var isUpdateActionBusy: Bool {
        switch model.updateState {
        case .checking, .installing:
            return true
        case .idle, .upToDate, .available, .failed:
            return false
        }
    }

    private var updateButtonHelp: String {
        switch model.updateState {
        case .checking:
            return L10n.Update.checkingStatus
        case .upToDate(let version):
            return L10n.Update.upToDateStatus(version)
        case .available(let release):
            return L10n.Update.availableStatus(release.tagName)
        case .installing:
            return L10n.Update.updatingStatus
        case .idle, .failed:
            return L10n.MenuBar.checkUpdatesHelp
        }
    }

    private enum PlaybackStatusKind: Equatable {
        case playing
        case paused
        case idle
    }

    private var playbackStatusKind: PlaybackStatusKind {
        guard model.snapshot.isSpotifyRunning else { return .idle }
        switch model.snapshot.status {
        case .playing: return .playing
        case .paused: return .paused
        case .stopped: return .idle
        }
    }

    private var statusLabel: String {
        switch playbackStatusKind {
        case .playing: return L10n.MenuBar.statusPlaying
        case .paused: return L10n.MenuBar.statusPaused
        case .idle: return L10n.MenuBar.statusIdle
        }
    }

    private var statusColor: Color {
        switch playbackStatusKind {
        case .playing: return .green
        case .paused: return .orange
        case .idle: return .gray.opacity(0.65)
        }
    }

    private var statusBadgeTint: Color {
        switch playbackStatusKind {
        case .playing: return .green
        case .paused: return .orange
        case .idle: return .primary
        }
    }

    private var statusTextColor: Color {
        switch playbackStatusKind {
        case .playing: return .green
        case .paused: return .orange
        case .idle: return .secondary
        }
    }

    private struct LayoutAnimationKey: Equatable {
        let updateBannerTag: Int
        let isPermissionDenied: Bool
        let hasBridgeError: Bool
        let isLyricsFailedWithTrack: Bool
        let isLyricsNotFoundBannerVisible: Bool
        let isLyricsPickerExpanded: Bool
        let showTimingOffsetRow: Bool
        let hasDurationMismatchWarning: Bool
    }

    private var layoutAnimationKey: LayoutAnimationKey {
        let updateTag: Int
        switch model.updateState {
        case .available: updateTag = 1
        case .installing: updateTag = 2
        case .failed: updateTag = 3
        case .idle, .checking, .upToDate: updateTag = 0
        }

        return LayoutAnimationKey(
            updateBannerTag: updateTag,
            isPermissionDenied: model.isAutomationPermissionDenied,
            hasBridgeError: !model.isAutomationPermissionDenied && model.lastBridgeError != nil,
            isLyricsFailedWithTrack: isLyricsFailed && model.snapshot.track != nil,
            isLyricsNotFoundBannerVisible: isLyricsNotFoundBannerVisible,
            isLyricsPickerExpanded: isLyricsPickerExpanded && canSearchLyrics,
            showTimingOffsetRow: showTimingOffsetRow,
            hasDurationMismatchWarning: syncedDurationMismatchSeconds != nil
        )
    }
}
