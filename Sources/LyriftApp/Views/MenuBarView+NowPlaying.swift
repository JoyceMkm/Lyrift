import LyriftCore
import SwiftUI

extension MenuBarView {
    // MARK: - 2. Hero "Now Playing" Card

    var nowPlayingCard: some View {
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

                        HStack(spacing: 4) {
                            sourceStatusPill

                            if canSearchLyrics {
                                manualSearchTriggerButton
                            }
                        }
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
            .help("\(sourceLabel) · \(model.lyricsState.document?.isUserSelected == true ? L10n.MenuBar.restoreAutomaticLyricsHelp : L10n.MenuBar.reloadLyricsHelp)")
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

    private var manualSearchTriggerButton: some View {
        Button {
            toggleLyricsPicker()
        } label: {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(isLyricsPickerExpanded ? Color.accentColor : Color.secondary)
                .frame(height: 11)
        }
        .buttonStyle(
            MenuBarPillButtonStyle(
                tint: isLyricsPickerExpanded ? .accentColor : nil,
                isEmphasized: isLyricsPickerExpanded,
                horizontalPadding: 5.5,
                verticalPadding: 2.5,
                pressedScale: 0.94
            )
        )
        .fixedSize()
        .help(L10n.LyricsPicker.buttonHelp)
        .accessibilityLabel(L10n.LyricsPicker.buttonHelp)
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

    // MARK: - Media Kind & Emblem Styling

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
        guard let track = model.snapshot.track else { return .music }
        if track.isPodcastEpisode {
            return .podcast
        }
        if track.isAdvertisement {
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
}
