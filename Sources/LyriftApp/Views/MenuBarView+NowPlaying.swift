import AppKit
import LyriftCore
import SwiftUI
import UniformTypeIdentifiers

extension MenuBarView {
    // MARK: - 2. Hero "Now Playing" Card

    var nowPlayingCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 9) {
                nowPlayingEmblem

                VStack(alignment: .leading, spacing: 2) {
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

            if model.snapshot.track != nil {
                HStack(spacing: 4) {
                    sourceStatusPill

                    Spacer(minLength: 4)

                    if canSearchLyrics {
                        manualSearchTriggerButton
                    }

                    MenuBarMoreActionsMenu(
                        canImportLRC: model.snapshot.track?.isMusicTrack == true,
                        canExportLRC: model.canExportCurrentLRC,
                        onOpenFullLyrics: { model.openFullLyricsWindow() },
                        onImportLRC: { presentImportLRCPanel() },
                        onExportLRC: { presentExportLRCPanel() }
                    )
                }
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
        let metadata = resolvedSourceMetadata
        let reloadActionHelp = model.lyricsState.document?.isUserSelected == true
            ? L10n.MenuBar.restoreAutomaticLyricsHelp
            : L10n.MenuBar.reloadLyricsHelp

        let pillLabel = HStack(spacing: 3.5) {
            if metadata.isPinnedManual {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .fixedSize()
                    .accessibilityHidden(true)
            } else if metadata.isLocalFile {
                Image(systemName: "doc.text")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .accessibilityHidden(true)
            }

            Text(metadata.compactLabel)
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
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 8.5, weight: .semibold))
                        .opacity(0.82)
                        .fixedSize()
                        .accessibilityHidden(true)
                }
            }
        }
        .foregroundStyle(
            isLyricsFailed
                ? Color.orange
                : (metadata.isPinnedManual ? Color.accentColor : Color.secondary)
        )

        if canReload {
            Button {
                model.reloadCurrentLyrics()
            } label: {
                pillLabel
            }
            .buttonStyle(
                MenuBarPillButtonStyle(
                    tint: isLyricsFailed ? .orange : (metadata.isPinnedManual ? .accentColor : nil),
                    isEmphasized: isLyricsFailed || metadata.isPinnedManual,
                    horizontalPadding: 6.5,
                    verticalPadding: 2.5,
                    pressedScale: 0.96
                )
            )
            .help("\(metadata.fullLabel) · \(reloadActionHelp)")
            .accessibilityElement(children: .combine)
            .accessibilityLabel(metadata.fullLabel)
            .accessibilityHint(reloadActionHelp)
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
                .accessibilityElement(children: .combine)
                .accessibilityLabel(metadata.fullLabel)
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

    // MARK: - Local .lrc Import / Export Panels

    private func presentImportLRCPanel() {
        guard model.snapshot.track?.isMusicTrack == true else { return }
        let appModel = model
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if let lrcType = UTType(filenameExtension: "lrc") {
            panel.allowedContentTypes = [lrcType]
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                await appModel.importLocalLRC(from: url)
            }
        }
    }

    private func presentExportLRCPanel() {
        guard model.canExportCurrentLRC else { return }
        let appModel = model
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if let lrcType = UTType(filenameExtension: "lrc") {
            panel.allowedContentTypes = [lrcType]
        }
        panel.nameFieldStringValue = Self.sanitizedLRCFilename(
            for: appModel.snapshot.track,
            document: appModel.lyricsState.document
        )
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                appModel.exportCurrentLRC(to: url)
            }
        }
    }

    private static let illegalFilenameCharacters = CharacterSet(charactersIn: "/:\\*?\"<>|\u{0000}")
        .union(.controlCharacters)
        .union(.newlines)

    private static func sanitizedLRCFilename(for track: Track?, document: LyricsDocument?) -> String {
        let artist = (track?.artist ?? document?.artistName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (track?.name ?? document?.trackName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let rawBase: String
        switch (artist.isEmpty, name.isEmpty) {
        case (false, false):
            rawBase = "\(artist) - \(name)"
        case (true, false):
            rawBase = name
        case (false, true):
            rawBase = artist
        case (true, true):
            rawBase = "lyrics"
        }

        let replaced = rawBase.unicodeScalars.map {
            illegalFilenameCharacters.contains($0) ? Character(" ") : Character($0)
        }
        let collapsed = String(replaced)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))

        let safeStem = collapsed.isEmpty ? "lyrics" : collapsed
        return safeStem.lowercased().hasSuffix(".lrc") ? safeStem : "\(safeStem).lrc"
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

    private struct SourceMetadata {
        let compactLabel: String
        let fullLabel: String
        let isPinnedManual: Bool
        let isLocalFile: Bool
    }

    private var resolvedSourceMetadata: SourceMetadata {
        switch model.lyricsState {
        case .idle:
            return SourceMetadata(
                compactLabel: L10n.MenuBar.sourceIdle,
                fullLabel: L10n.MenuBar.sourceIdle,
                isPinnedManual: false,
                isLocalFile: false
            )
        case .loading:
            return SourceMetadata(
                compactLabel: L10n.MenuBar.sourceLoading,
                fullLabel: L10n.MenuBar.sourceLoading,
                isPinnedManual: false,
                isLocalFile: false
            )
        case .notFound:
            return SourceMetadata(
                compactLabel: L10n.MenuBar.sourceNotFound,
                fullLabel: L10n.MenuBar.sourceNotFound,
                isPinnedManual: false,
                isLocalFile: false
            )
        case .failed:
            return SourceMetadata(
                compactLabel: L10n.MenuBar.sourceFailed,
                fullLabel: L10n.MenuBar.sourceFailed,
                isPinnedManual: false,
                isLocalFile: false
            )
        case .notApplicable:
            let label: String
            switch mediaKind {
            case .podcast:
                label = L10n.MenuBar.sourcePodcast
            case .advertisement:
                label = L10n.MenuBar.sourceAdvertisement
            case .music:
                label = L10n.MenuBar.sourceNonMusic
            }
            return SourceMetadata(
                compactLabel: label,
                fullLabel: label,
                isPinnedManual: false,
                isLocalFile: false
            )
        case .loaded(let doc, let fromCache):
            let isPinnedManual = doc.isUserSelected && doc.provider != .local
            let isLocalFile = doc.provider == .local

            var orderedTags: [String] = []
            if isPinnedManual {
                orderedTags.append(L10n.MenuBar.tagManual)
            }
            if doc.kind == .instrumental {
                orderedTags.append(L10n.MenuBar.tagInstrumental)
            } else {
                if doc.kind == .plain {
                    orderedTags.append(L10n.MenuBar.tagPlain)
                }
                if doc.hasWordTimings {
                    orderedTags.append(L10n.MenuBar.tagKaraoke)
                }
                if doc.hasTranslation {
                    orderedTags.append(L10n.MenuBar.tagBilingual)
                }
                if doc.hasRomanization {
                    orderedTags.append(L10n.MenuBar.tagRomaji)
                }
            }
            if fromCache && !doc.isUserSelected && !isLocalFile {
                orderedTags.append(L10n.MenuBar.tagCached)
            }

            let providerName = doc.provider.displayName
            let fullParts = [providerName] + orderedTags
            let compactParts = Self.prioritizedCompactSourceParts(
                providerName: providerName,
                tags: orderedTags,
                hasLeadingIcon: isPinnedManual || isLocalFile
            )

            return SourceMetadata(
                compactLabel: compactParts.joined(separator: " · "),
                fullLabel: fullParts.joined(separator: " · "),
                isPinnedManual: isPinnedManual,
                isLocalFile: isLocalFile
            )
        }
    }

    /// Selects the highest-priority tags that fit comfortably inside the `316pt` popover row
    /// while leaving full metadata available in tooltips and VoiceOver labels.
    private static func prioritizedCompactSourceParts(
        providerName: String,
        tags: [String],
        hasLeadingIcon: Bool
    ) -> [String] {
        var result = [providerName]
        guard !tags.isEmpty else { return result }

        let maxInlineTags = 3
        let budgetPoints: Double = hasLeadingIcon ? 168 : 178
        var usedPoints = estimatedPillTextWidth(providerName)

        for tag in tags {
            guard result.count - 1 < maxInlineTags else { break }
            let addition = 8.5 + estimatedPillTextWidth(tag) // " · " + tag
            if result.count == 1 || usedPoints + addition <= budgetPoints {
                result.append(tag)
                usedPoints += addition
            }
        }
        return result
    }

    private static func estimatedPillTextWidth(_ text: String) -> Double {
        var width: Double = 0
        for scalar in text.unicodeScalars {
            width += scalar.value < 0x80 ? 5.3 : 9.8
        }
        return width
    }
}

// MARK: - Compact Lyrics Actions Menu

private struct MenuBarMoreActionsMenu: View {
    let canImportLRC: Bool
    let canExportLRC: Bool
    let onOpenFullLyrics: () -> Void
    let onImportLRC: () -> Void
    let onExportLRC: () -> Void

    @State private var isHovered = false
    @Environment(\.isMenuBarPopoverVisible) private var isPopoverVisible

    private let shape = Capsule(style: .continuous)

    var body: some View {
        Menu {
            Button(action: onOpenFullLyrics) {
                Label(L10n.MenuBar.fullLyricsButton, systemImage: "text.quote")
            }

            Divider()

            Button(action: onImportLRC) {
                Label(L10n.MenuBar.importLRCButton, systemImage: "square.and.arrow.down")
            }
            .disabled(!canImportLRC)

            Button(action: onExportLRC) {
                Label(L10n.MenuBar.exportLRCButton, systemImage: "square.and.arrow.up")
            }
            .disabled(!canExportLRC)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(height: 11)
                .padding(.horizontal, 5.5)
                .padding(.vertical, 2.5)
                .background(
                    shape.fill(Color.primary.opacity(isHovered ? 0.09 : 0.055))
                )
                .overlay(
                    shape.strokeBorder(Color.primary.opacity(isHovered ? 0.17 : 0.09), lineWidth: 0.5)
                )
                .contentShape(shape)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .animation(LyriftMotion.micro, value: isHovered)
        .onHover { isHovered = isPopoverVisible && $0 }
        .onChange(of: isPopoverVisible) { _, visible in
            if !visible && isHovered {
                isHovered = false
            }
        }
        .onDisappear {
            if isHovered {
                isHovered = false
            }
        }
        .help(L10n.MenuBar.moreActionsHelp)
        .accessibilityLabel(L10n.MenuBar.moreActionsHelp)
    }
}
