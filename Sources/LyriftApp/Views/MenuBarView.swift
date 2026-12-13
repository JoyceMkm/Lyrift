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
            .help(model.settings.isOverlayVisible ? "隐藏悬浮歌词" : "显示悬浮歌词")
        }
    }

    private func updateAvailableBanner(_ release: ReleaseInfo) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("发现新版本 \(release.tagName)")
                    .font(.system(size: 11.5, weight: .semibold))
                Text("支持一键下载覆盖重启")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("更新") {
                model.installUpdate(release)
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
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

    private func stageDescription(_ stage: UpdateInstallStage) -> String {
        switch stage {
        case .downloading(let progress):
            return "正在下载更新… \(Int((progress * 100).rounded()))%"
        case .verifying:
            return "正在校验安装包…"
        case .mounting:
            return "正在解压安装包…"
        case .preparingSwap:
            return "正在替换应用…"
        case .readyToRelaunch:
            return "正在重启 Lyrift…"
        }
    }

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("需要 Spotify 自动化权限", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.orange)
            Text("用于读取播放进度及播控。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Button("前往设置") { model.openAutomationSettings() }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                Button("重试") { model.retryAutomationPermission() }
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
                    Text(track.artist.isEmpty ? "未知歌手" : track.artist)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text(model.snapshot.isSpotifyRunning ? "未在播放" : "Spotify 未运行")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("播放后自动同步歌词")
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
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Button {
                    model.reloadCurrentLyrics()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("重新匹配歌词")
            }

            Spacer()

            HStack(spacing: 4) {
                Button("-") { model.adjustOffset(by: -0.5) }
                    .controlSize(.mini)
                Button(formattedOffset(model.userOffset)) { model.resetOffset() }
                    .controlSize(.mini)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .help("点击归零")
                Button("+") { model.adjustOffset(by: 0.5) }
                    .controlSize(.mini)
            }
        }
        .padding(.horizontal, 2)
    }

    private var controlsBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("显示歌词")
                    .font(.system(size: 12))
                Spacer()
                Toggle("", isOn: $model.settings.isOverlayVisible)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }

            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("鼠标穿透")
                        .font(.system(size: 12))
                    Text("按住 ⌥ 可拖动")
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
                Text("字号")
                    .font(.system(size: 12))
                Spacer()
                HStack(spacing: 4) {
                    Button("A-") { model.decreaseFontSize() }
                        .controlSize(.mini)
                    Button("\(Int(model.settings.fontSize))") { model.resetFontSize() }
                        .controlSize(.mini)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .frame(minWidth: 28)
                        .help("重置字号 (⌘0)")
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
            Button("居中") { model.resetOverlayPosition() }
                .buttonStyle(.borderless)
                .font(.system(size: 11.5))

            Spacer()

            Button("设置 ⌘,") { model.openSettingsWindow() }
                .buttonStyle(.borderless)
                .font(.system(size: 11.5))
                .keyboardShortcut(",", modifiers: .command)

            Text("·")
                .foregroundStyle(.quaternary)

            Button("退出") { NSApplication.shared.terminate(nil) }
                .buttonStyle(.borderless)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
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
        case .idle: return "待机"
        case .loading: return "搜索中…"
        case .notFound: return "无歌词"
        case .loaded(let doc, let fromCache):
            var parts = [doc.provider.displayName]
            if doc.kind == .instrumental {
                parts.append("纯音乐")
            } else if doc.hasTranslation {
                parts.append("双语")
            }
            if fromCache {
                parts.append("缓存")
            }
            return parts.joined(separator: " · ")
        }
    }

    private func formattedOffset(_ offset: TimeInterval) -> String {
        if abs(offset) < 0.01 { return "0.0s" }
        return String(format: "%+.1fs", offset)
    }
}
