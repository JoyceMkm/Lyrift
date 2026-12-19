import AppKit
import LyriftCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Formatting & Export Helpers

enum FullLyricsFormatter {
    /// Formats a lyric timestamp as `[mm:ss]` (clamping negative or non-finite values to `[00:00]`).
    static func timestamp(for seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "[00:00]" }
        let total = Int(seconds.rounded(.down))
        let minutes = total / 60
        let secs = total % 60
        return String(format: "[%02d:%02d]", minutes, secs)
    }

    /// Formats a single lyric line for clipboard copying, honoring active romaji/translation preferences.
    static func copyableLine(
        _ line: LyricLine,
        showRomanization: Bool,
        showTranslation: Bool
    ) -> String {
        var parts: [String] = []
        if showRomanization, let romaji = line.romanization?.trimmingCharacters(in: .whitespacesAndNewlines), !romaji.isEmpty {
            parts.append(romaji)
        }
        let primary = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !primary.isEmpty {
            parts.append(primary)
        }
        if showTranslation, let translation = line.translation?.trimmingCharacters(in: .whitespacesAndNewlines), !translation.isEmpty {
            parts.append(translation)
        }
        return parts.joined(separator: "\n")
    }

    /// Formats a complete `LyricsDocument` for Copy All clipboard export.
    static func copyableText(
        for document: LyricsDocument,
        showRomanization: Bool,
        showTranslation: Bool
    ) -> String? {
        switch document.kind {
        case .synced:
            let blocks = document.lines.compactMap { line -> String? in
                let formatted = copyableLine(
                    line,
                    showRomanization: showRomanization,
                    showTranslation: showTranslation
                )
                return formatted.isEmpty ? nil : formatted
            }
            guard !blocks.isEmpty else { return nil }
            let separator = (showRomanization || showTranslation) ? "\n\n" : "\n"
            return blocks.joined(separator: separator)
        case .plain:
            if let plain = document.plainText?.trimmingCharacters(in: .whitespacesAndNewlines), !plain.isEmpty {
                return plain
            }
            let lines = document.lines
                .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        case .instrumental:
            return nil
        }
    }

    /// Produces a filesystem-safe `.lrc` filename for `NSSavePanel`.
    static func sanitizedExportFilename(for track: Track?, document: LyricsDocument?) -> String {
        let baseName: String
        if let track {
            let title = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            if !artist.isEmpty && !title.isEmpty {
                baseName = "\(artist) - \(title)"
            } else if !title.isEmpty {
                baseName = title
            } else {
                baseName = "lyrics"
            }
        } else if let doc = document, !doc.trackName.isEmpty {
            baseName = doc.trackName
        } else {
            baseName = "lyrics"
        }

        let forbidden = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = baseName
            .components(separatedBy: forbidden)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let finalBase = cleaned.isEmpty ? "lyrics" : cleaned
        return "\(finalBase).lrc"
    }
}

// MARK: - User Live-Scroll Observer

/// Zero-size AppKit observer that attaches to SwiftUI `ScrollView`'s backing `NSScrollView`
/// and reports ONLY genuine user scrolls (`willStartLiveScrollNotification`), never programmatic
/// `ScrollViewProxy.scrollTo` updates, with 0% idle CPU and clean teardown.
private struct ScrollViewUserScrollObserver: NSViewRepresentable {
    let onUserScrollStart: @MainActor () -> Void

    private final class TokenBag: @unchecked Sendable {
        private let lock = NSLock()
        private var tokens: [NSObjectProtocol] = []

        func replace(_ newTokens: [NSObjectProtocol]) {
            lock.lock()
            let old = tokens
            tokens = newTokens
            lock.unlock()
            for token in old {
                NotificationCenter.default.removeObserver(token)
            }
        }

        deinit {
            replace([])
        }
    }

    final class ObserverNSView: NSView {
        var onUserScrollStart: (@MainActor () -> Void)?
        private let tokenBag = TokenBag()
        private weak var observedScrollView: NSScrollView?
        private var isTornDown = false

        override var intrinsicContentSize: NSSize { .zero }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attachIfNeeded()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            attachIfNeeded()
        }

        func attachIfNeeded() {
            guard !isTornDown else { return }
            let scrollView = enclosingScrollView
            guard scrollView !== observedScrollView else { return }
            observedScrollView = scrollView
            guard let scrollView else {
                tokenBag.replace([])
                return
            }

            let center = NotificationCenter.default
            let liveScrollToken = center.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isTornDown else { return }
                    self.onUserScrollStart?()
                }
            }

            scrollView.contentView.postsBoundsChangedNotifications = true
            let dragScrollToken = center.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isTornDown, NSEvent.pressedMouseButtons != 0 else { return }
                    self.onUserScrollStart?()
                }
            }
            tokenBag.replace([liveScrollToken, dragScrollToken])
        }

        func tearDown() {
            isTornDown = true
            tokenBag.replace([])
            observedScrollView = nil
            onUserScrollStart = nil
        }
    }

    func makeNSView(context: Context) -> ObserverNSView {
        let view = ObserverNSView(frame: .zero)
        view.onUserScrollStart = onUserScrollStart
        return view
    }

    func updateNSView(_ nsView: ObserverNSView, context: Context) {
        nsView.onUserScrollStart = onUserScrollStart
        nsView.attachIfNeeded()
    }

    static func dismantleNSView(_ nsView: ObserverNSView, coordinator: ()) {
        nsView.tearDown()
    }
}

// MARK: - Full Lyrics Reader Window Controller

/// Lazy-created, zero-idle-RAM macOS utility window controller for reading, searching,
/// copying, seeking, and importing/exporting full lyrics.
@MainActor
final class FullLyricsWindowController: NSObject, NSWindowDelegate {
    static let defaultSize = NSSize(width: 460, height: 600)
    static let minSize = NSSize(width: 380, height: 440)

    private let model: AppModel
    private var window: NSWindow?
    private var lastWindowFrame: NSRect?

    var isKeyWindow: Bool {
        window?.isKeyWindow ?? false
    }

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    func show() {
        model.isFullLyricsWindowOpen = true

        if let window {
            window.title = L10n.FullLyrics.windowTitle
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingController(
            rootView: FullLyricsReaderView(
                model: model,
                onRequestImportLRC: { [weak self] in self?.presentImportLRCPanel() },
                onRequestExportLRC: { [weak self] in self?.presentExportLRCPanel() }
            )
        )
        hosting.sizingOptions = []

        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.tabbingMode = .disallowed
        window.title = L10n.FullLyrics.windowTitle
        window.titlebarAppearsTransparent = true
        window.minSize = Self.minSize
        // Keep false under Swift ARC so `close()` never over-releases; we release `self.window`
        // and detach `contentViewController` in `windowWillClose(_:)` for 0 RAM when closed.
        window.isReleasedWhenClosed = false
        window.delegate = self

        if let savedFrame = lastWindowFrame {
            window.setFrame(clampedFrame(savedFrame), display: false)
        } else {
            window.setContentSize(Self.defaultSize)
            window.center()
        }

        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func tearDown() {
        guard let window else {
            model.isFullLyricsWindowOpen = false
            return
        }
        window.delegate = nil
        window.contentViewController = nil
        window.orderOut(nil)
        self.window = nil
        model.isFullLyricsWindowOpen = false
    }

    // MARK: - NSWindowDelegate

    func windowDidMiniaturize(_ notification: Notification) {
        model.isFullLyricsWindowOpen = false
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        model.isFullLyricsWindowOpen = true
    }

    func windowWillClose(_ notification: Notification) {
        let closingWindow = (notification.object as? NSWindow) ?? window
        if let closingWindow {
            lastWindowFrame = closingWindow.frame
            closingWindow.delegate = nil
            closingWindow.contentViewController = nil
        }
        if closingWindow == nil || closingWindow === self.window {
            self.window = nil
        }
        model.isFullLyricsWindowOpen = false
    }

    // MARK: - LRC Import / Export File Panels

    private func presentImportLRCPanel() {
        guard model.snapshot.track?.isMusicTrack == true else { return }

        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = L10n.MenuBar.importLRCButton
        panel.allowedContentTypes = Self.lrcOpenContentTypes()

        let handleResponse: @MainActor (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            Task { @MainActor [weak self] in
                await self?.model.importLocalLRC(from: url)
            }
        }

        if let hostWindow = window {
            panel.beginSheetModal(for: hostWindow) { response in
                MainActor.assumeIsolated {
                    handleResponse(response)
                }
            }
        } else {
            panel.begin { response in
                MainActor.assumeIsolated {
                    handleResponse(response)
                }
            }
        }
    }

    private func presentExportLRCPanel() {
        guard model.canExportCurrentLRC else { return }

        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.title = L10n.MenuBar.exportLRCButton
        panel.allowedContentTypes = Self.lrcSaveContentTypes()
        panel.nameFieldStringValue = FullLyricsFormatter.sanitizedExportFilename(
            for: model.snapshot.track,
            document: model.lyricsState.document
        )

        let handleResponse: @MainActor (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            self.model.exportCurrentLRC(to: url)
        }

        if let hostWindow = window {
            panel.beginSheetModal(for: hostWindow) { response in
                MainActor.assumeIsolated {
                    handleResponse(response)
                }
            }
        } else {
            panel.begin { response in
                MainActor.assumeIsolated {
                    handleResponse(response)
                }
            }
        }
    }

    private static func lrcOpenContentTypes() -> [UTType] {
        var types: [UTType] = []
        if let lrcType = UTType(filenameExtension: "lrc") {
            types.append(lrcType)
        }
        if !types.contains(.plainText) {
            types.append(.plainText)
        }
        return types
    }

    private static func lrcSaveContentTypes() -> [UTType] {
        if let lrcType = UTType(filenameExtension: "lrc") {
            return [lrcType]
        }
        return [.plainText]
    }

    private func clampedFrame(_ frame: NSRect) -> NSRect {
        let targetScreen = NSScreen.screens.first(where: { screen in
            screen.frame.contains(NSPoint(x: frame.midX, y: frame.midY))
        }) ?? NSScreen.main ?? NSScreen.screens.first

        guard let visible = targetScreen?.visibleFrame else { return frame }

        let width = min(max(Self.minSize.width, frame.width), visible.width)
        let height = min(max(Self.minSize.height, frame.height), visible.height)
        let maxX = max(visible.minX, visible.maxX - width)
        let maxY = max(visible.minY, visible.maxY - height)
        let originX = min(max(frame.origin.x, visible.minX), maxX)
        let originY = min(max(frame.origin.y, visible.minY), maxY)
        return NSRect(x: originX, y: originY, width: width, height: height)
    }
}

// MARK: - Full Lyrics Reader View

private struct FullLyricsReaderView: View {
    let model: AppModel
    let onRequestImportLRC: () -> Void
    let onRequestExportLRC: () -> Void

    @State private var isFollowingPlayback = true
    @State private var followRequestToken = 0
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var document: LyricsDocument? {
        model.lyricsState.document
    }

    private var isSyncedLyricsAvailable: Bool {
        document?.kind == .synced && document?.lines.isEmpty == false
    }

    private var copyableFullText: String? {
        guard let document else { return nil }
        return FullLyricsFormatter.copyableText(
            for: document,
            showRomanization: model.settings.showRomanization,
            showTranslation: model.settings.showTranslation
        )
    }

    private var canImportLRC: Bool {
        model.snapshot.track?.isMusicTrack == true
    }

    var body: some View {
        ZStack {
            LyriftVisualEffectView(
                material: .underWindowBackground,
                blendingMode: .behindWindow,
                state: .active,
                isEmphasized: false
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                headerSection
                hairlineDivider
                bodySection
            }
            .overlay(alignment: .bottom) {
                if let toast = model.hudToast {
                    readerToastBadge(toast)
                        .id(toast.id)
                        .padding(.bottom, isSyncedLyricsAvailable ? 42 : 16)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)).combined(with: .offset(y: 6))
                        )
                }
            }
        }
        .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: model.hudToast?.id)
        .frame(minWidth: FullLyricsWindowController.minSize.width, minHeight: FullLyricsWindowController.minSize.height)
        .onChange(of: model.snapshot.track?.cacheKey) { _, _ in
            isFollowingPlayback = true
            followRequestToken &+= 1
        }
    }

    // MARK: - Vibrant Translucent Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(headerTitle)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(model.snapshot.track != nil ? .primary : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let artistLine = headerSubtitle {
                        Text(artistLine)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                headerActionsMenu
            }

            HStack(spacing: 6) {
                if let tagSummary = providerTagSummary {
                    metadataPill(text: tagSummary, tint: nil)
                }

                if let mismatchSeconds = durationMismatchSeconds {
                    metadataPill(
                        text: L10n.MenuBar.durationMismatchWarning(mismatchSeconds),
                        tint: .orange
                    )
                }

                Spacer(minLength: 6)

                if isSyncedLyricsAvailable {
                    followPlaybackButton
                }

                copyAllButton
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 12)
        .background {
            LyriftVisualEffectView(
                material: .headerView,
                blendingMode: .withinWindow,
                state: .active,
                isEmphasized: false
            )
        }
    }

    private var headerTitle: String {
        if let track = model.snapshot.track {
            let trimmed = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? track.displayTitle : trimmed
        }
        return model.snapshot.isSpotifyRunning
            ? L10n.MenuBar.notPlaying
            : L10n.MenuBar.spotifyNotRunning
    }

    private var headerSubtitle: String? {
        guard let track = model.snapshot.track else {
            return L10n.MenuBar.autoSyncHint
        }
        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return artist.isEmpty ? L10n.MenuBar.unknownArtist : artist
    }

    private var providerTagSummary: String? {
        switch model.lyricsState {
        case .loaded(let doc, let fromCache):
            var parts = [doc.provider.displayName]
            switch doc.kind {
            case .instrumental:
                parts.append(L10n.MenuBar.tagInstrumental)
            case .plain:
                parts.append(L10n.MenuBar.tagPlain)
            case .synced:
                if doc.hasWordTimings {
                    parts.append(L10n.MenuBar.tagKaraoke)
                }
                if doc.hasRomanization {
                    parts.append(L10n.MenuBar.tagRomaji)
                }
                if doc.hasTranslation {
                    parts.append(L10n.MenuBar.tagBilingual)
                }
            }
            if doc.isUserSelected {
                parts.append(L10n.MenuBar.tagManual)
            } else if fromCache {
                parts.append(L10n.MenuBar.tagCached)
            }
            return parts.joined(separator: " · ")
        case .loading:
            return L10n.MenuBar.sourceLoading
        case .notFound:
            return model.snapshot.track != nil ? L10n.MenuBar.sourceNotFound : nil
        case .failed:
            return model.snapshot.track != nil ? L10n.MenuBar.sourceFailed : nil
        case .notApplicable:
            guard let track = model.snapshot.track else { return nil }
            if track.isPodcastEpisode { return L10n.MenuBar.sourcePodcast }
            if track.isAdvertisement { return L10n.MenuBar.sourceAdvertisement }
            return L10n.MenuBar.sourceNonMusic
        case .idle:
            return nil
        }
    }

    private var durationMismatchSeconds: Int? {
        guard let doc = document,
              let duration = model.snapshot.track?.duration,
              let mismatch = doc.durationMismatch(against: duration),
              mismatch > 4
        else {
            return nil
        }
        return Int(mismatch.rounded())
    }

    private func metadataPill(text: String, tint: Color?) -> some View {
        let shape = Capsule(style: .continuous)
        return Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(tint ?? .secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                shape.fill(
                    tint.map { $0.opacity(colorScheme == .dark ? 0.18 : 0.12) }
                        ?? Color.primary.opacity(0.06)
                )
            )
            .overlay(
                shape.strokeBorder(
                    tint.map { $0.opacity(0.32) } ?? Color.primary.opacity(0.09),
                    lineWidth: 0.5
                )
            )
    }

    private var followPlaybackButton: some View {
        let needsRecenter = !isFollowingPlayback
        return Button {
            isFollowingPlayback = true
            followRequestToken &+= 1
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isFollowingPlayback ? "location.fill" : "scope")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(L10n.FullLyrics.syncToCurrent)
                    .font(.system(size: 11, weight: needsRecenter ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(needsRecenter ? Color.accentColor : Color.secondary)
        }
        .buttonStyle(
            MenuBarPillButtonStyle(
                tint: needsRecenter ? .accentColor : nil,
                isEmphasized: needsRecenter,
                horizontalPadding: 9,
                verticalPadding: 4,
                pressedScale: 0.95
            )
        )
        .help(L10n.FullLyrics.syncToCurrent)
    }

    private var copyAllButton: some View {
        Button {
            copyAllLyrics()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 10, weight: .medium))
                Text(L10n.FullLyrics.copyAll)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.primary)
        }
        .buttonStyle(
            MenuBarPillButtonStyle(
                tint: nil,
                isEmphasized: false,
                horizontalPadding: 9,
                verticalPadding: 4,
                pressedScale: 0.95
            )
        )
        .disabled(copyableFullText == nil)
        .help(L10n.FullLyrics.copyAll)
    }

    private var headerActionsMenu: some View {
        Menu {
            Button {
                onRequestImportLRC()
            } label: {
                Label(L10n.MenuBar.importLRCButton, systemImage: "square.and.arrow.down")
            }
            .disabled(!canImportLRC)

            Button {
                onRequestExportLRC()
            } label: {
                Label(L10n.MenuBar.exportLRCButton, systemImage: "square.and.arrow.up")
            }
            .disabled(!model.canExportCurrentLRC)

            if canImportLRC {
                Divider()
                Button {
                    model.reloadCurrentLyrics()
                } label: {
                    Label(
                        document?.isUserSelected == true
                            ? L10n.MenuBar.restoreAutomaticLyricsHelp
                            : L10n.MenuBar.reloadLyricsHelp,
                        systemImage: "arrow.clockwise"
                    )
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n.MenuBar.moreActionsHelp)
        .accessibilityLabel(L10n.MenuBar.moreActionsHelp)
    }

    // MARK: - Body States

    @ViewBuilder
    private var bodySection: some View {
        switch model.lyricsState {
        case .loading:
            centeredStateView(
                symbolName: nil,
                title: L10n.Overlay.searchingLyrics,
                subtitle: nil,
                showsSpinner: true,
                showsImportButton: false
            )
        case .loaded(let doc, _):
            switch doc.kind {
            case .synced where !doc.lines.isEmpty:
                syncedLyricsBody(doc: doc)
            case .plain:
                if let plain = doc.plainText?.trimmingCharacters(in: .whitespacesAndNewlines), !plain.isEmpty {
                    plainLyricsBody(text: plain)
                } else {
                    centeredStateView(
                        symbolName: "text.quote",
                        title: L10n.FullLyrics.emptyTitle,
                        subtitle: nil,
                        showsSpinner: false,
                        showsImportButton: canImportLRC
                    )
                }
            case .instrumental:
                centeredStateView(
                    symbolName: "pianokeys",
                    title: L10n.Overlay.instrumentalTitle,
                    subtitle: model.snapshot.track?.displayTitle,
                    showsSpinner: false,
                    showsImportButton: canImportLRC
                )
            default:
                centeredStateView(
                    symbolName: "text.quote",
                    title: L10n.FullLyrics.emptyTitle,
                    subtitle: nil,
                    showsSpinner: false,
                    showsImportButton: canImportLRC
                )
            }
        case .notFound:
            centeredStateView(
                symbolName: "text.magnifyingglass",
                title: L10n.FullLyrics.emptyTitle,
                subtitle: L10n.Overlay.noSyncedLyrics,
                showsSpinner: false,
                showsImportButton: canImportLRC
            )
        case .failed(let message):
            centeredStateView(
                symbolName: "exclamationmark.triangle",
                title: L10n.MenuBar.lyricsFailedBannerTitle,
                subtitle: message.isEmpty ? nil : message,
                showsSpinner: false,
                showsImportButton: canImportLRC
            )
        case .notApplicable:
            centeredStateView(
                symbolName: "music.note.list",
                title: L10n.FullLyrics.emptyTitle,
                subtitle: L10n.Overlay.nonMusicStatus,
                showsSpinner: false,
                showsImportButton: false
            )
        case .idle:
            centeredStateView(
                symbolName: "music.note.list",
                title: L10n.FullLyrics.emptyTitle,
                subtitle: model.snapshot.track == nil ? L10n.Overlay.waitingForSpotify : nil,
                showsSpinner: false,
                showsImportButton: canImportLRC
            )
        }
    }

    private func syncedLyricsBody(doc: LyricsDocument) -> some View {
        let activeIndex = model.currentFrame.currentIndex

        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(doc.lines.enumerated()), id: \.offset) { index, line in
                            FullLyricsLineRow(
                                line: line,
                                isActive: activeIndex == index,
                                isPast: activeIndex.map { index < $0 } ?? false,
                                showRomanization: model.settings.showRomanization,
                                showTranslation: model.settings.showTranslation,
                                onSeek: {
                                    isFollowingPlayback = true
                                    model.seek(to: line.time)
                                    scrollToLine(index, with: proxy, animated: true)
                                },
                                onCopyLine: {
                                    copySingleLine(line)
                                }
                            )
                            .id(index)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 16)
                    .background {
                        ScrollViewUserScrollObserver {
                            if isFollowingPlayback {
                                isFollowingPlayback = false
                            }
                        }
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                .onAppear {
                    if let activeIndex {
                        scrollToLine(activeIndex, with: proxy, animated: false)
                    }
                }
                .onChange(of: activeIndex) { _, newIndex in
                    guard isFollowingPlayback, let newIndex else { return }
                    scrollToLine(newIndex, with: proxy, animated: true)
                }
                .onChange(of: followRequestToken) { _, _ in
                    guard isFollowingPlayback, let activeIndex else { return }
                    scrollToLine(activeIndex, with: proxy, animated: true)
                }
            }

            hairlineDivider

            HStack(spacing: 6) {
                Image(systemName: "hand.tap")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.tertiary)

                Text(L10n.FullLyrics.clickToSeekHint)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .background {
                LyriftVisualEffectView(
                    material: .headerView,
                    blendingMode: .withinWindow,
                    state: .active,
                    isEmphasized: false
                )
            }
        }
    }

    private func plainLyricsBody(text: String) -> some View {
        ScrollView(.vertical) {
            Text(text)
                .font(.system(size: 14.5, weight: .regular))
                .lineSpacing(7)
                .foregroundStyle(.primary.opacity(0.92))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.vertical, 20)
        }
    }

    private func centeredStateView(
        symbolName: String?,
        title: String,
        subtitle: String?,
        showsSpinner: Bool,
        showsImportButton: Bool
    ) -> some View {
        VStack(spacing: 12) {
            if showsSpinner {
                ProgressView()
                    .controlSize(.regular)
            } else if let symbolName {
                Image(systemName: symbolName)
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }

            VStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                }
            }

            if showsImportButton {
                Button {
                    onRequestImportLRC()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 11, weight: .semibold))
                        Text(L10n.MenuBar.importLRCButton)
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(
                    MenuBarPillButtonStyle(
                        tint: .accentColor,
                        isEmphasized: true,
                        horizontalPadding: 14,
                        verticalPadding: 6,
                        pressedScale: 0.96
                    )
                )
                .padding(.top, 4)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Helpers

    private var hairlineDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08))
            .frame(height: 0.5)
    }

    private func scrollToLine(_ index: Int, with proxy: ScrollViewProxy, animated: Bool) {
        if animated && !reduceMotion {
            withAnimation(LyriftMotion.gentle) {
                proxy.scrollTo(index, anchor: .center)
            }
        } else {
            proxy.scrollTo(index, anchor: .center)
        }
    }

    private func copyAllLyrics() {
        guard let text = copyableFullText else { return }
        writeToPasteboard(text)
    }

    private func copySingleLine(_ line: LyricLine) {
        let text = FullLyricsFormatter.copyableLine(
            line,
            showRomanization: model.settings.showRomanization,
            showTranslation: model.settings.showTranslation
        )
        guard !text.isEmpty else { return }
        writeToPasteboard(text)
    }

    private func readerToastBadge(_ toast: HUDToast) -> some View {
        let shape = Capsule(style: .continuous)
        return HStack(spacing: 5.5) {
            if let symbolName = toast.symbolName, !symbolName.isEmpty {
                Image(systemName: symbolName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            Text(toast.text)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background {
            shape
                .fill(.regularMaterial)
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.34 : 0.16), radius: 8, x: 0, y: 3)
        }
        .overlay {
            shape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10), lineWidth: 0.5)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }

    private func writeToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        model.showHUDToast(symbolName: "doc.on.doc", text: L10n.FullLyrics.copiedToast)
    }
}

// MARK: - Synced Lyric Line Row

private struct FullLyricsLineRow: View {
    let line: LyricLine
    let isActive: Bool
    let isPast: Bool
    let showRomanization: Bool
    let showTranslation: Bool
    let onSeek: () -> Void
    let onCopyLine: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var displayPrimaryText: String {
        let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "· · ·" : trimmed
    }

    private var romanizationText: String? {
        guard showRomanization,
              let raw = line.romanization?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else {
            return nil
        }
        return raw
    }

    private var translationText: String? {
        guard showTranslation,
              let raw = line.translation?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else {
            return nil
        }
        return raw
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        Button(action: onSeek) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(FullLyricsFormatter.timestamp(for: line.time))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(isActive ? Color.accentColor.opacity(0.85) : Color.secondary.opacity(0.75))
                    .opacity(isHovered ? 0.92 : (isActive ? 0.65 : 0.0))
                    .frame(width: 48, alignment: .trailing)
                    .animation(LyriftMotion.micro, value: isHovered)

                VStack(alignment: .leading, spacing: 3) {
                    if let romaji = romanizationText {
                        Text(romaji)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(
                                isActive
                                    ? Color.accentColor.opacity(0.88)
                                    : Color.secondary.opacity(isPast ? 0.62 : 0.78)
                            )
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Text(displayPrimaryText)
                        .font(.system(size: 15.5, weight: isActive ? .semibold : .regular))
                        .foregroundStyle(primaryTextColor)
                        .fixedSize(horizontal: false, vertical: true)

                    if let translation = translationText {
                        Text(translation)
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundStyle(
                                isActive
                                    ? Color.primary.opacity(0.76)
                                    : Color.secondary.opacity(isPast ? 0.65 : 0.85)
                            )
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .scaleEffect(isActive && !reduceMotion ? 1.02 : 1.0, anchor: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8.5)
            .background {
                shape.fill(rowBackgroundColor)
            }
            .overlay(alignment: .leading) {
                if isActive {
                    Capsule(style: .continuous)
                        .fill(Color.accentColor)
                        .frame(width: 3)
                        .padding(.vertical, 8)
                        .padding(.leading, 3)
                        .transition(.opacity)
                }
            }
            .overlay {
                if isActive {
                    shape.strokeBorder(
                        Color.accentColor.opacity(colorScheme == .dark ? 0.28 : 0.20),
                        lineWidth: 0.5
                    )
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: isActive)
        .animation(LyriftMotion.micro, value: isHovered)
        .contextMenu {
            Button {
                onCopyLine()
            } label: {
                Label(L10n.FullLyrics.copyLine, systemImage: "doc.on.doc")
            }
        }
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityHint(L10n.FullLyrics.clickToSeekHint)
    }

    private var primaryTextColor: Color {
        if isActive {
            return .primary
        }
        if isPast {
            return .secondary.opacity(0.76)
        }
        return .primary.opacity(0.86)
    }

    private var rowBackgroundColor: Color {
        if isActive {
            return Color.accentColor.opacity(colorScheme == .dark ? 0.16 : 0.10)
        }
        if isHovered {
            return Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045)
        }
        return .clear
    }
}
