import AppKit
import LyriftCore
import SwiftUI

struct MenuBarView: View {
    @Bindable var model: AppModel
    @State private var isPopoverVisible = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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

            if case let .failed(message) = model.lyricsState, model.snapshot.track != nil {
                lyricsFailedBanner(message)
                    .transition(bannerTransition)
            }

            quickTilesRow

            tuningCard

            sectionDivider

            footerRow
        }
        .padding(14)
        .frame(width: 316)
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
        .help(L10n.MenuBar.openSettingsHelp)
        .accessibilityLabel(L10n.MenuBar.openSettingsHelp)
    }

    // MARK: - 2. Hero "Now Playing" Card

    private var nowPlayingCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 9) {
                nowPlayingEmblem

                VStack(alignment: .leading, spacing: 1.5) {
                    if let track = model.snapshot.track {
                        Text(track.name)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Text(track.artist.isEmpty ? L10n.MenuBar.unknownArtist : track.artist)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        sourceStatusPill
                            .padding(.top, 2.5)
                    } else {
                        Text(
                            model.snapshot.isSpotifyRunning
                                ? L10n.MenuBar.notPlaying
                                : L10n.MenuBar.spotifyNotRunning
                        )
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                        Text(L10n.MenuBar.autoSyncHint)
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if model.snapshot.isSpotifyRunning {
                    playbackControlCluster
                }
            }

            if let track = model.snapshot.track, track.duration > 0 {
                PlaybackProgressMicroBar(
                    snapshot: model.snapshot,
                    showTimeLabels: true,
                    barHeight: 2.5,
                    tint: isPlaying ? .accentColor : Color.primary.opacity(0.38),
                    isActive: isPopoverVisible
                )
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .lyriftCardSurface(cornerRadius: 11)
    }

    private var nowPlayingEmblem: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        return ZStack {
            if isPlaying {
                shape.fill(activeEmblemGradient)

                if mediaKind == .music {
                    shape.fill(
                        LinearGradient(
                            colors: [Color.clear, Color.pink.opacity(0.28), Color.orange.opacity(0.20)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                }
            } else {
                shape.fill(idleEmblemGradient)
            }

            shape.fill(
                LinearGradient(
                    colors: [Color.white.opacity(isPlaying ? 0.28 : 0.16), .clear],
                    startPoint: .top,
                    endPoint: .center
                )
            )

            shape.strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(isPlaying ? 0.34 : (colorScheme == .dark ? 0.18 : 0.28)),
                        Color.black.opacity(0.10)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.5
            )

            Image(systemName: mediaKind.symbolName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isPlaying ? Color.white : Color.white.opacity(0.92))
                .shadow(color: Color.black.opacity(0.18), radius: 1, x: 0, y: 0.5)
        }
        .frame(width: 38, height: 38)
        .shadow(
            color: isPlaying ? emblemGlowColor.opacity(colorScheme == .dark ? 0.28 : 0.18) : .clear,
            radius: 5,
            x: 0,
            y: 2
        )
        .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.gentle, value: isPlaying)
        .animation(LyriftMotion.micro, value: mediaKind)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var sourceStatusPill: some View {
        let canReload = model.lyricsState != .notApplicable
        let pillLabel = HStack(spacing: 3.5) {
            Text(sourceLabel)
                .font(.system(size: 9.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)

            if canReload {
                if case .loading = model.lyricsState, isPopoverVisible {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.50)
                        .frame(width: 9, height: 9)
                        .fixedSize()
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 8.5, weight: .semibold))
                        .opacity(0.82)
                        .fixedSize()
                }
            }
        }
        .foregroundStyle(isLyricsFailed ? Color.orange : Color.secondary)

        if canReload {
            Button {
                model.reloadCurrentLyrics()
            } label: {
                pillLabel
            }
            .buttonStyle(
                MenuBarPillButtonStyle(
                    tint: isLyricsFailed ? .orange : nil,
                    isEmphasized: isLyricsFailed,
                    horizontalPadding: 6.5,
                    verticalPadding: 2.5,
                    pressedScale: 0.96
                )
            )
            .help("\(sourceLabel) · \(L10n.MenuBar.reloadLyricsHelp)")
        } else {
            pillLabel
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5)
                )
        }
    }

    private var playbackControlCluster: some View {
        HStack(spacing: 2) {
            Button {
                model.previousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.lyriftTactile(shape: .circle, tone: .adaptive, pressedScale: 0.90))
            .help(L10n.Overlay.previousTrackHelp)
            .accessibilityLabel(L10n.Overlay.previousTrackHelp)

            Button {
                model.playPause()
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isPlaying ? Color.accentColor : Color.primary)
                    .offset(x: isPlaying ? 0 : 0.75)
                    .frame(width: 28, height: 28)
                    .background(
                        Circle()
                            .fill(
                                isPlaying
                                    ? Color.accentColor.opacity(colorScheme == .dark ? 0.24 : 0.14)
                                    : Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.075)
                            )
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isPlaying
                                    ? Color.accentColor.opacity(colorScheme == .dark ? 0.40 : 0.28)
                                    : Color.primary.opacity(0.10),
                                lineWidth: 0.5
                            )
                    )
            }
            .buttonStyle(.lyriftTactile(shape: .circle, tone: .adaptive, pressedScale: 0.90))
            .help(isPlaying ? L10n.Overlay.pauseHelp : L10n.Overlay.playHelp)
            .accessibilityLabel(isPlaying ? L10n.Overlay.pauseHelp : L10n.Overlay.playHelp)

            Button {
                model.nextTrack()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.lyriftTactile(shape: .circle, tone: .adaptive, pressedScale: 0.90))
            .help(L10n.Overlay.nextTrackHelp)
            .accessibilityLabel(L10n.Overlay.nextTrackHelp)
        }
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
                helpText: L10n.MenuBar.holdOptionToDrag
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
                HStack(spacing: 8) {
                    LyriftIconBadge(systemImage: "clock.arrow.2.circlepath", color: .indigo)

                    Text(L10n.MenuBar.syncOffset)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)

                    Spacer(minLength: 6)

                    LyriftStepperPill(
                        valueText: formattedOffset(model.userOffset),
                        tone: .adaptive,
                        minValueWidth: 44,
                        decrementHelp: L10n.Overlay.delayLyricsHelp,
                        resetHelp: L10n.MenuBar.resetOffsetHelp,
                        incrementHelp: L10n.Overlay.advanceLyricsHelp,
                        isDecrementDisabled: model.userOffset <= -15,
                        isIncrementDisabled: model.userOffset >= 15,
                        onDecrement: { model.adjustOffset(by: -0.5) },
                        onReset: { model.resetOffset() },
                        onIncrement: { model.adjustOffset(by: 0.5) }
                    )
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
            .frame(height: 20)
        }
        .buttonStyle(
            MenuBarPillButtonStyle(
                tint: isOn ? .accentColor : nil,
                isEmphasized: isOn,
                horizontalPadding: 9,
                verticalPadding: 2,
                pressedScale: 0.95
            )
        )
        .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: isOn)
        .help(L10n.Settings.showTranslation)
        .accessibilityValue(isOn ? L10n.MenuBar.tileLyricsOn : L10n.MenuBar.tileLyricsOff)
    }

    // MARK: - 5. Alert & Update Banners

    private func updateAvailableBanner(_ release: ReleaseInfo) -> some View {
        HStack(alignment: .center, spacing: 9) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(L10n.Update.newVersionFound(release.tagName))
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                Text(
                    release.canAutoInstall
                        ? L10n.Update.oneClickInstallSubtitle
                        : L10n.Update.manualDownloadSubtitle
                )
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            }

            Spacer(minLength: 4)

            if release.canAutoInstall {
                Button(L10n.Update.updateButton) {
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
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lyriftCardSurface(cornerRadius: 10, tint: .accentColor)
    }

    private func updateProgressBanner(_ stage: UpdateInstallStage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(stageDescription(stage))
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }

            if case let .downloading(progress) = stage {
                ProgressView(value: progress)
                    .controlSize(.small)
            } else if isPopoverVisible {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lyriftCardSurface(cornerRadius: 10, tint: .accentColor)
    }

    private func updateFailedBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.red)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.Update.updateFailedTitle)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.red)
                    Text(message)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }

            HStack(spacing: 6) {
                Button(L10n.MenuBar.retry) {
                    model.checkForUpdates(silent: false)
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)

                Button(L10n.Update.viewReleasePageButton) {
                    model.openReleasesPage()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)

                Spacer()

                Button(L10n.MenuBar.dismiss) {
                    model.dismissUpdateError()
                }
                .controlSize(.small)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lyriftCardSurface(cornerRadius: 10, tint: .red)
    }

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.MenuBar.permissionTitle)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.orange)
                    Text(L10n.MenuBar.permissionSubtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 6) {
                Button(L10n.MenuBar.openSystemSettings) {
                    model.openAutomationSettings()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)

                Button(L10n.MenuBar.retry) {
                    model.retryAutomationPermission()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lyriftCardSurface(cornerRadius: 10, tint: .orange)
    }

    private func bridgeErrorBanner(_ errorMessage: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.red)
                .padding(.top, 1)

            Text(errorMessage)
                .font(.system(size: 10.5))
                .foregroundStyle(.red)
                .lineLimit(3)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lyriftCardSurface(cornerRadius: 10, tint: .red)
    }

    private func lyricsFailedBanner(_ message: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.MenuBar.lyricsFailedBannerTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.orange)
                if !message.isEmpty {
                    Text(message)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 4)

            Button(L10n.MenuBar.retry) {
                model.reloadCurrentLyrics()
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lyriftCardSurface(cornerRadius: 10, tint: .orange)
    }

    // MARK: - 6. Footer Action Bar

    private var footerRow: some View {
        HStack(spacing: 4) {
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
                model.openSettingsWindow()
            } label: {
                HStack(spacing: 4.5) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11, weight: .medium))
                    Text(L10n.MenuBar.settingsShortcut)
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
            .keyboardShortcut(",", modifiers: .command)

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
        }
    }

    // MARK: - Helpers & Derived State

    private var sectionDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.5)
    }

    private var cardHairlineDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.07))
            .frame(height: 0.5)
    }

    private var bannerTransition: AnyTransition {
        .opacity.combined(with: .scale(scale: 0.98))
    }

    private var showTimingOffsetRow: Bool {
        model.snapshot.track != nil && model.lyricsState != .notApplicable
    }

    private var isPlaying: Bool {
        model.snapshot.isSpotifyRunning && model.snapshot.status == .playing
    }

    private var isLyricsFailed: Bool {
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

    private enum MediaKind: Equatable {
        case music
        case podcast
        case advertisement

        var symbolName: String {
            switch self {
            case .music: return "music.note"
            case .podcast: return "mic.fill"
            case .advertisement: return "megaphone.fill"
            }
        }
    }

    private var mediaKind: MediaKind {
        let lower = model.snapshot.track?.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if lower.hasPrefix("spotify:episode:") {
            return .podcast
        }
        if lower.hasPrefix("spotify:ad:") {
            return .advertisement
        }
        return .music
    }

    private var activeEmblemGradient: LinearGradient {
        switch mediaKind {
        case .music:
            return LinearGradient(
                colors: [Color.accentColor, Color.accentColor.opacity(0.82)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .podcast:
            return LinearGradient(
                colors: [Color.purple.opacity(0.92), Color.indigo],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .advertisement:
            return LinearGradient(
                colors: [Color.orange.opacity(0.92), Color.yellow.opacity(0.78)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    private var idleEmblemGradient: LinearGradient {
        if colorScheme == .dark {
            return LinearGradient(
                colors: [Color(white: 0.34), Color(white: 0.25)],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            return LinearGradient(
                colors: [Color(white: 0.56), Color(white: 0.46)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private var emblemGlowColor: Color {
        switch mediaKind {
        case .music: return .accentColor
        case .podcast: return .purple
        case .advertisement: return .orange
        }
    }

    private struct LayoutAnimationKey: Equatable {
        let updateBannerTag: Int
        let isPermissionDenied: Bool
        let hasBridgeError: Bool
        let isLyricsFailedWithTrack: Bool
        let showTimingOffsetRow: Bool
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
            showTimingOffsetRow: showTimingOffsetRow
        )
    }

    private func stageDescription(_ stage: UpdateInstallStage) -> String {
        switch stage {
        case .downloading(let progress):
            return L10n.Update.stageDownloading(Int((progress * 100).rounded()))
        case .verifying:
            return L10n.Update.stageVerifying
        case .mounting:
            return L10n.Update.stageMounting
        case .preparingSwap:
            return L10n.Update.stagePreparingSwap
        case .readyToRelaunch:
            return L10n.Update.stageReadyToRelaunch
        }
    }

    private var sourceLabel: String {
        switch model.lyricsState {
        case .idle: return L10n.MenuBar.sourceIdle
        case .loading: return L10n.MenuBar.sourceLoading
        case .notFound: return L10n.MenuBar.sourceNotFound
        case .failed: return L10n.MenuBar.sourceFailed
        case .notApplicable:
            switch mediaKind {
            case .podcast:
                return L10n.MenuBar.sourcePodcast
            case .advertisement:
                return L10n.MenuBar.sourceAdvertisement
            case .music:
                return L10n.MenuBar.sourceNonMusic
            }
        case .loaded(let doc, let fromCache):
            var parts = [doc.provider.displayName]
            if doc.kind == .instrumental {
                parts.append(L10n.MenuBar.tagInstrumental)
            } else if doc.hasTranslation {
                parts.append(L10n.MenuBar.tagBilingual)
            }
            if fromCache {
                parts.append(L10n.MenuBar.tagCached)
            }
            return parts.joined(separator: " · ")
        }
    }

    private func formattedOffset(_ offset: TimeInterval) -> String {
        if abs(offset) < 0.01 { return "0.0s" }
        return String(format: "%+.1fs", offset)
    }
}

// MARK: - Control Center Quick Tile

private enum ControlCenterTileTone: Equatable {
    case accent(Color)
    case subtleTint(Color)
    case neutral
}

private struct ControlCenterTile: View {
    let systemImage: String
    let title: String
    let subtitle: String
    let tone: ControlCenterTileTone
    let helpText: String
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                iconBadge

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(titleColor)
                        .lineLimit(1)

                    Text(subtitle)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(subtitleColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(ControlCenterTileButtonStyle(tone: tone))
        .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: tone)
        .help(helpText)
        .accessibilityLabel(title)
        .accessibilityValue(subtitle)
    }

    private var iconBadge: some View {
        ZStack {
            Circle()
                .fill(iconCircleGradient)

            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(isIconFilled ? 0.26 : 0.10), .clear],
                        startPoint: .top,
                        endPoint: .center
                    )
                )

            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(iconForeground)
                .shadow(color: isIconFilled ? Color.black.opacity(0.14) : .clear, radius: 0.5, x: 0, y: 0.5)
        }
        .frame(width: 26, height: 26)
        .accessibilityHidden(true)
    }

    private var isIconFilled: Bool {
        switch tone {
        case .accent, .subtleTint:
            return true
        case .neutral:
            return false
        }
    }

    private var iconCircleGradient: LinearGradient {
        switch tone {
        case .accent(let color):
            return LinearGradient(
                colors: [color.opacity(0.90), color],
                startPoint: .top,
                endPoint: .bottom
            )
        case .subtleTint(let color):
            let baseOpacity = colorScheme == .dark ? 0.72 : 0.78
            return LinearGradient(
                colors: [color.opacity(baseOpacity), color.opacity(baseOpacity + 0.10)],
                startPoint: .top,
                endPoint: .bottom
            )
        case .neutral:
            let fill = Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08)
            return LinearGradient(colors: [fill, fill], startPoint: .top, endPoint: .bottom)
        }
    }

    private var iconForeground: Color {
        switch tone {
        case .accent, .subtleTint:
            return .white
        case .neutral:
            return .secondary
        }
    }

    private var titleColor: Color {
        switch tone {
        case .accent, .subtleTint:
            return .primary
        case .neutral:
            return Color.primary.opacity(0.84)
        }
    }

    private var subtitleColor: Color {
        switch tone {
        case .accent(let color):
            return color
        case .subtleTint, .neutral:
            return .secondary
        }
    }
}

private struct ControlCenterTileButtonStyle: ButtonStyle {
    let tone: ControlCenterTileTone

    func makeBody(configuration: Configuration) -> some View {
        TileBody(configuration: configuration, tone: tone)
    }

    private struct TileBody: View {
        let configuration: ButtonStyleConfiguration
        let tone: ControlCenterTileTone

        @State private var isHovered = false
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)

        var body: some View {
            configuration.label
                .background(shape.fill(backgroundColor))
                .overlay(shape.strokeBorder(borderColor, lineWidth: 0.5))
                .contentShape(shape)
                .scaleEffect((configuration.isPressed && !reduceMotion) ? 0.965 : 1.0)
                .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: configuration.isPressed)
                .animation(LyriftMotion.micro, value: isHovered)
                .onHover { isHovered = $0 }
        }

        private var backgroundColor: Color {
            let dark = colorScheme == .dark
            switch tone {
            case .accent(let color):
                if configuration.isPressed { return color.opacity(dark ? 0.28 : 0.20) }
                if isHovered { return color.opacity(dark ? 0.22 : 0.16) }
                return color.opacity(dark ? 0.16 : 0.11)
            case .subtleTint(let color):
                if configuration.isPressed { return color.opacity(dark ? 0.20 : 0.14) }
                if isHovered { return color.opacity(dark ? 0.15 : 0.105) }
                return color.opacity(dark ? 0.105 : 0.075)
            case .neutral:
                if configuration.isPressed { return Color.primary.opacity(dark ? 0.13 : 0.10) }
                if isHovered { return Color.primary.opacity(dark ? 0.095 : 0.075) }
                return Color.primary.opacity(dark ? 0.055 : 0.045)
            }
        }

        private var borderColor: Color {
            let dark = colorScheme == .dark
            switch tone {
            case .accent(let color):
                return color.opacity(isHovered ? (dark ? 0.48 : 0.38) : (dark ? 0.34 : 0.26))
            case .subtleTint(let color):
                return color.opacity(isHovered ? (dark ? 0.34 : 0.26) : (dark ? 0.22 : 0.17))
            case .neutral:
                return Color.primary.opacity(isHovered ? 0.15 : 0.08)
            }
        }
    }
}

// MARK: - Tactile Capsule Pill Button Style

private struct MenuBarPillButtonStyle: ButtonStyle {
    let tint: Color?
    let isEmphasized: Bool
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    let pressedScale: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        PillBody(
            configuration: configuration,
            tint: tint,
            isEmphasized: isEmphasized,
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding,
            pressedScale: pressedScale
        )
    }

    private struct PillBody: View {
        let configuration: ButtonStyleConfiguration
        let tint: Color?
        let isEmphasized: Bool
        let horizontalPadding: CGFloat
        let verticalPadding: CGFloat
        let pressedScale: CGFloat

        @State private var isHovered = false
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private let shape = Capsule(style: .continuous)

        var body: some View {
            configuration.label
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .background(shape.fill(fillColor))
                .overlay(shape.strokeBorder(strokeColor, lineWidth: 0.5))
                .contentShape(shape)
                .scaleEffect((configuration.isPressed && !reduceMotion) ? pressedScale : 1.0)
                .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: configuration.isPressed)
                .animation(LyriftMotion.micro, value: isHovered)
                .onHover { isHovered = $0 }
        }

        private var fillColor: Color {
            let dark = colorScheme == .dark
            if let tint, isEmphasized {
                if configuration.isPressed { return tint.opacity(dark ? 0.32 : 0.24) }
                if isHovered { return tint.opacity(dark ? 0.26 : 0.19) }
                return tint.opacity(dark ? 0.20 : 0.14)
            }
            if configuration.isPressed { return Color.primary.opacity(0.13) }
            if isHovered { return Color.primary.opacity(0.09) }
            return Color.primary.opacity(0.055)
        }

        private var strokeColor: Color {
            let dark = colorScheme == .dark
            if let tint, isEmphasized {
                return tint.opacity(isHovered ? (dark ? 0.52 : 0.44) : (dark ? 0.38 : 0.32))
            }
            return Color.primary.opacity(isHovered ? 0.17 : 0.09)
        }
    }
}
