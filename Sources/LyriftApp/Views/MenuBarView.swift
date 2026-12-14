import LyriftCore
import SwiftUI

struct MenuBarView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow

            if case let .available(release) = model.updateState {
                updateAvailableBanner(release)
            } else if case let .installing(_, stage) = model.updateState {
                updateProgressBanner(stage)
            } else if case let .failed(message) = model.updateState {
                updateFailedBanner(message)
            }

            if model.isAutomationPermissionDenied {
                permissionBanner
            } else if let errorMessage = model.lastBridgeError {
                Text(errorMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            nowPlayingCard

            if case let .failed(message) = model.lyricsState, model.snapshot.track != nil {
                lyricsFailedBanner(message)
            }

            if model.snapshot.track != nil {
                lyricsSyncRow
            }

            Divider()

            controlsBlock

            Divider()

            footerRow
        }
        .padding(12)
        .frame(width: 288)
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)
            Text("Lyrift")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            Button {
                model.settings.isOverlayVisible.toggle()
            } label: {
                Image(systemName: model.settings.isOverlayVisible ? "eye" : "eye.slash")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(model.settings.isOverlayVisible ? Color.primary : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(model.settings.isOverlayVisible ? L10n.MenuBar.hideOverlayHelp : L10n.MenuBar.showOverlayHelp)
        }
    }

    private func updateAvailableBanner(_ release: ReleaseInfo) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.Update.newVersionFound(release.tagName))
                    .font(.system(size: 11.5, weight: .semibold))
                Text(
                    release.canAutoInstall
                        ? L10n.Update.oneClickInstallSubtitle
                        : L10n.Update.manualDownloadSubtitle
                )
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            }
            Spacer()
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
        .padding(9)
        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func updateProgressBanner(_ stage: UpdateInstallStage) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(stageDescription(stage))
                .font(.system(size: 11, weight: .medium))
            if case let .downloading(progress) = stage {
                ProgressView(value: progress)
                    .controlSize(.small)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func updateFailedBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(L10n.Update.updateFailedTitle, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.red)
            Text(message)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(3)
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
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func lyricsFailedBanner(_ message: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Label(L10n.MenuBar.lyricsFailedBannerTitle, systemImage: "wifi.exclamationmark")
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
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(L10n.MenuBar.permissionTitle, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.orange)
            Text(L10n.MenuBar.permissionSubtitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Button(L10n.MenuBar.openSystemSettings) { model.openAutomationSettings() }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                Button(L10n.MenuBar.retry) { model.retryAutomationPermission() }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var nowPlayingCard: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if let track = model.snapshot.track {
                    Text(track.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(track.artist.isEmpty ? L10n.MenuBar.unknownArtist : track.artist)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text(model.snapshot.isSpotifyRunning ? L10n.MenuBar.notPlaying : L10n.MenuBar.spotifyNotRunning)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(L10n.MenuBar.autoSyncHint)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 4)

            if model.snapshot.isSpotifyRunning {
                HStack(spacing: 10) {
                    Button { model.previousTrack() } label: {
                        Image(systemName: "backward.fill")
                    }
                    Button { model.playPause() } label: {
                        Image(systemName: model.snapshot.status == .playing ? "pause.fill" : "play.fill")
                            .frame(width: 12)
                    }
                    Button { model.nextTrack() } label: {
                        Image(systemName: "forward.fill")
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var lyricsSyncRow: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                Text(sourceLabel)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isLyricsFailed ? Color.orange : Color.secondary)
                    .lineLimit(1)

                if model.lyricsState != .notApplicable {
                    Button {
                        model.reloadCurrentLyrics()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.MenuBar.reloadLyricsHelp)
                }
            }

            Spacer()

            if model.lyricsState != .notApplicable {
                HStack(spacing: 4) {
                    Button("-") { model.adjustOffset(by: -0.5) }
                        .controlSize(.mini)
                    Button(formattedOffset(model.userOffset)) { model.resetOffset() }
                        .controlSize(.mini)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .help(L10n.MenuBar.resetOffsetHelp)
                    Button("+") { model.adjustOffset(by: 0.5) }
                        .controlSize(.mini)
                }
            }
        }
        .padding(.horizontal, 2)
    }

    private var controlsBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.MenuBar.showLyrics)
                    .font(.system(size: 12))
                Spacer()
                Toggle("", isOn: $model.settings.isOverlayVisible)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }

            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.MenuBar.clickThrough)
                        .font(.system(size: 12))
                    Text(L10n.MenuBar.holdOptionToDrag)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Toggle("", isOn: $model.settings.isClickThroughLocked)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }

            HStack {
                Text(L10n.MenuBar.fontSize)
                    .font(.system(size: 12))
                Spacer()
                HStack(spacing: 4) {
                    Button("A-") { model.decreaseFontSize() }
                        .controlSize(.mini)
                    Button("\(Int(model.settings.fontSize))") { model.resetFontSize() }
                        .controlSize(.mini)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .frame(minWidth: 28)
                        .help(L10n.MenuBar.resetFontSizeHelp)
                    Button("A+") { model.increaseFontSize() }
                        .controlSize(.mini)
                }
            }

            Picker("", selection: $model.settings.displayMode) {
                ForEach(LyricsDisplayMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.small)
        }
    }

    private var footerRow: some View {
        HStack {
            Button(L10n.MenuBar.centerOverlay) { model.resetOverlayPosition() }
                .buttonStyle(.borderless)
                .font(.system(size: 11.5))

            Spacer()

            Button(L10n.MenuBar.settingsShortcut) { model.openSettingsWindow() }
                .buttonStyle(.borderless)
                .font(.system(size: 11.5))
                .keyboardShortcut(",", modifiers: .command)

            Text("·")
                .foregroundStyle(.quaternary)

            Button(L10n.MenuBar.quit) { NSApplication.shared.terminate(nil) }
                .buttonStyle(.borderless)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
    }

    private var isLyricsFailed: Bool {
        if case .failed = model.lyricsState { return true }
        return false
    }

    private var statusColor: Color {
        if !model.snapshot.isSpotifyRunning { return .gray.opacity(0.6) }
        switch model.snapshot.status {
        case .playing: return .green
        case .paused: return .orange
        case .stopped: return .gray.opacity(0.6)
        }
    }

    private var sourceLabel: String {
        switch model.lyricsState {
        case .idle: return L10n.MenuBar.sourceIdle
        case .loading: return L10n.MenuBar.sourceLoading
        case .notFound: return L10n.MenuBar.sourceNotFound
        case .failed: return L10n.MenuBar.sourceFailed
        case .notApplicable:
            let lower = model.snapshot.track?.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            if lower.hasPrefix("spotify:episode:") {
                return L10n.MenuBar.sourcePodcast
            }
            if lower.hasPrefix("spotify:ad:") {
                return L10n.MenuBar.sourceAdvertisement
            }
            return L10n.MenuBar.sourceNonMusic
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
