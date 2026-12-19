import AppKit
import LyriftCore
import SwiftUI

extension MenuBarView {
    // MARK: - 2b. Inline Manual Lyrics Search & Candidate Picker

    var lyricsPickerCard: some View {
        let isApplyingAny = model.applyingCandidateID != nil
        let isSearchDisabled = pickerQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isApplyingAny
        let trackDuration = model.snapshot.track?.duration

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)

                    TextField(L10n.LyricsPicker.searchPlaceholder, text: $pickerQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .focused($isPickerFieldFocused)
                        .onAppear { isPickerFieldFocused = true }
                        .onSubmit {
                            handlePickerFieldSubmit()
                        }
                        .disabled(isApplyingAny)

                    if !pickerQuery.isEmpty && !isApplyingAny {
                        Button {
                            pickerQuery = ""
                            highlightedCandidateIndex = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.Settings.clear)
                    }
                }
                .padding(.horizontal, 7.5)
                .padding(.vertical, 4.5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.52 : 0.85))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.12), lineWidth: 0.5)
                )

                Button {
                    submitPickerSearch()
                } label: {
                    Text(L10n.LyricsPicker.searchButton)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(isSearchDisabled ? Color.secondary : Color.accentColor)
                        .lineLimit(1)
                }
                .buttonStyle(
                    MenuBarPillButtonStyle(
                        tint: isSearchDisabled ? nil : .accentColor,
                        isEmphasized: !isSearchDisabled,
                        horizontalPadding: 8,
                        verticalPadding: 4.5,
                        pressedScale: 0.95
                    )
                )
                .fixedSize()
                .disabled(isSearchDisabled)

                Button {
                    closeLyricsPicker()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.lyriftTactile(shape: .circle, tone: .adaptive, pressedScale: 0.90))
                .help(L10n.LyricsPicker.close)
                .accessibilityLabel(L10n.LyricsPicker.close)
            }

            if let errorMessage = model.candidateSearchError, !errorMessage.isEmpty {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                        .accessibilityHidden(true)
                    Text(errorMessage)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if model.isSearchingCandidates {
                HStack(spacing: 6) {
                    if isPopoverVisible {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.68)
                            .frame(width: 12, height: 12)
                    }
                    Text(L10n.LyricsPicker.searching)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            } else if model.candidateSearchResults.isEmpty {
                if model.candidateSearchError == nil {
                    HStack(spacing: 5) {
                        Image(systemName: "text.magnifyingglass")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                        Text(L10n.LyricsPicker.noResults)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }
            } else {
                cardHairlineDivider

                ScrollViewReader { scrollProxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(spacing: 3) {
                            ForEach(Array(model.candidateSearchResults.enumerated()), id: \.element.id) { index, candidate in
                                LyricsCandidateRow(
                                    candidate: candidate,
                                    trackDuration: trackDuration,
                                    isHighlighted: highlightedCandidateIndex == index,
                                    isApplying: model.applyingCandidateID == candidate.id,
                                    isDisabled: isApplyingAny,
                                    isPopoverVisible: isPopoverVisible
                                ) {
                                    applyCandidate(candidate)
                                }
                                .id(candidate.id)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .frame(height: min(204, CGFloat(model.candidateSearchResults.count) * 50 + 4))
                    .onChange(of: highlightedCandidateIndex) { _, newIndex in
                        guard let newIndex, model.candidateSearchResults.indices.contains(newIndex) else { return }
                        let targetID = model.candidateSearchResults[newIndex].id
                        if reduceMotion {
                            scrollProxy.scrollTo(targetID)
                        } else {
                            withAnimation(LyriftMotion.micro) {
                                scrollProxy.scrollTo(targetID)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lyriftCardSurface(cornerRadius: 11)
        .background {
            PickerKeyMonitorView(
                isActive: isPopoverVisible && isLyricsPickerExpanded,
                onMoveUp: { handlePickerMoveUp() },
                onMoveDown: { handlePickerMoveDown() },
                onReturn: { handlePickerReturnKey() },
                onEscape: { closeLyricsPicker() }
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onExitCommand {
            closeLyricsPicker()
        }
        .onChange(of: pickerQuery) { _, _ in
            if highlightedCandidateIndex != nil {
                highlightedCandidateIndex = nil
            }
        }
        .onChange(of: model.candidateSearchResults) { _, _ in
            if highlightedCandidateIndex != nil {
                highlightedCandidateIndex = nil
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.LyricsPicker.title)
    }

    // MARK: - Picker Actions & Keyboard Navigation

    func openLyricsPicker() {
        guard canSearchLyrics else { return }
        // Re-opening from a banner while the picker is already open must not discard the user's query.
        guard !isLyricsPickerExpanded else { return }
        let defaultQuery = model.defaultCandidateSearchQuery()
        pickerQuery = defaultQuery
        lastSubmittedPickerQuery = defaultQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        highlightedCandidateIndex = nil
        pickerSession += 1
        withAnimation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy) {
            isLyricsPickerExpanded = true
        }
        if !lastSubmittedPickerQuery.isEmpty {
            model.searchLyricsCandidates(query: lastSubmittedPickerQuery)
        }
    }

    func resetPickerStateOnPopoverHide() {
        if isLyricsPickerExpanded {
            isLyricsPickerExpanded = false
            model.clearCandidateSearch()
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
        isPickerFieldFocused = false
    }

    private func closeLyricsPicker() {
        highlightedCandidateIndex = nil
        isPickerFieldFocused = false
        withAnimation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy) {
            isLyricsPickerExpanded = false
        }
        model.clearCandidateSearch()
    }

    func toggleLyricsPicker() {
        if isLyricsPickerExpanded {
            closeLyricsPicker()
        } else {
            openLyricsPicker()
        }
    }

    private func submitPickerSearch() {
        let trimmed = pickerQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        highlightedCandidateIndex = nil
        lastSubmittedPickerQuery = trimmed
        model.searchLyricsCandidates(query: trimmed)
    }

    private func handlePickerFieldSubmit() {
        if applyHighlightedCandidateIfReady() {
            return
        }
        submitPickerSearch()
    }

    private func handlePickerMoveDown() -> Bool {
        guard model.applyingCandidateID == nil, !model.candidateSearchResults.isEmpty else {
            return false
        }
        if let current = highlightedCandidateIndex {
            highlightedCandidateIndex = min(model.candidateSearchResults.count - 1, current + 1)
        } else {
            highlightedCandidateIndex = 0
        }
        return true
    }

    private func handlePickerMoveUp() -> Bool {
        guard model.applyingCandidateID == nil,
              !model.candidateSearchResults.isEmpty,
              let current = highlightedCandidateIndex
        else {
            return false
        }
        if current > 0 {
            highlightedCandidateIndex = current - 1
        } else {
            highlightedCandidateIndex = nil
            isPickerFieldFocused = true
        }
        return true
    }

    private func handlePickerReturnKey() -> Bool {
        applyHighlightedCandidateIfReady()
    }

    @discardableResult
    private func applyHighlightedCandidateIfReady() -> Bool {
        guard model.applyingCandidateID == nil else { return false }
        let trimmed = pickerQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == lastSubmittedPickerQuery else { return false }
        guard let index = highlightedCandidateIndex,
              model.candidateSearchResults.indices.contains(index)
        else {
            return false
        }
        applyCandidate(model.candidateSearchResults[index])
        return true
    }

    private func applyCandidate(_ candidate: LyricsSearchCandidate) {
        let session = pickerSession
        Task {
            let applied = await model.applyLyricsCandidate(candidate)
            if applied && pickerSession == session {
                closeLyricsPicker()
            }
        }
    }
}

// MARK: - Window-Scoped Picker Keyboard Monitor

/// Intercepts `↑`, `↓`, `Return`, and `Esc` exclusively while the lyrics picker is expanded
/// and its host popover window is visible, respecting CJK IME composition (`hasMarkedText()`).
private struct PickerKeyMonitorView: NSViewRepresentable {
    let isActive: Bool
    let onMoveUp: @MainActor () -> Bool
    let onMoveDown: @MainActor () -> Bool
    let onReturn: @MainActor () -> Bool
    let onEscape: @MainActor () -> Void

    private final class LocalKeyMonitorBox: @unchecked Sendable {
        private let lock = NSLock()
        private var token: Any?

        var isInstalled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return token != nil
        }

        func replace(with newToken: Any?) {
            lock.lock()
            let previous = token
            token = newToken
            lock.unlock()

            if let previous {
                NSEvent.removeMonitor(previous)
            }
        }

        deinit {
            if let token {
                NSEvent.removeMonitor(token)
            }
        }
    }

    final class MonitorNSView: NSView {
        var isActive = false {
            didSet {
                if isActive != oldValue {
                    updateMonitor()
                }
            }
        }
        var onMoveUp: (@MainActor () -> Bool)?
        var onMoveDown: (@MainActor () -> Bool)?
        var onReturn: (@MainActor () -> Bool)?
        var onEscape: (@MainActor () -> Void)?

        private let monitorBox = LocalKeyMonitorBox()

        override var intrinsicContentSize: NSSize { .zero }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateMonitor()
        }

        func tearDown() {
            isActive = false
            monitorBox.replace(with: nil)
            onMoveUp = nil
            onMoveDown = nil
            onReturn = nil
            onEscape = nil
        }

        private func updateMonitor() {
            if isActive && window != nil {
                installMonitorIfNeeded()
            } else {
                monitorBox.replace(with: nil)
            }
        }

        private func installMonitorIfNeeded() {
            guard !monitorBox.isInstalled else { return }
            let token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
                guard modifiers.isEmpty else {
                    return event
                }
                let keyCode = event.keyCode
                guard keyCode == 53 || keyCode == 126 || keyCode == 125 || keyCode == 36 || keyCode == 76 else {
                    return event
                }
                let eventWindowNumber = event.windowNumber

                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard RunLoop.current.currentMode != .eventTracking,
                          let self,
                          self.isActive,
                          let hostWindow = self.window,
                          hostWindow.windowNumber == eventWindowNumber
                    else {
                        return false
                    }

                    if let textView = hostWindow.firstResponder as? NSTextView, textView.hasMarkedText() {
                        return false
                    }

                    switch keyCode {
                    case 53: // Escape
                        self.onEscape?()
                        return true
                    case 126: // Up Arrow
                        return self.onMoveUp?() == true
                    case 125: // Down Arrow
                        return self.onMoveDown?() == true
                    case 36, 76: // Return / Numpad Enter
                        return self.onReturn?() == true
                    default:
                        return false
                    }
                }
                return handled ? nil : event
            }
            monitorBox.replace(with: token)
        }
    }

    func makeNSView(context: Context) -> MonitorNSView {
        let view = MonitorNSView(frame: .zero)
        configure(view)
        return view
    }

    func updateNSView(_ nsView: MonitorNSView, context: Context) {
        configure(nsView)
    }

    static func dismantleNSView(_ nsView: MonitorNSView, coordinator: ()) {
        nsView.tearDown()
    }

    private func configure(_ view: MonitorNSView) {
        view.onMoveUp = onMoveUp
        view.onMoveDown = onMoveDown
        view.onReturn = onReturn
        view.onEscape = onEscape
        view.isActive = isActive
    }
}

// MARK: - Manual Lyrics Candidate Row

private struct LyricsCandidateRow: View {
    let candidate: LyricsSearchCandidate
    let trackDuration: TimeInterval?
    let isHighlighted: Bool
    let isApplying: Bool
    let isDisabled: Bool
    let isPopoverVisible: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3.5) {
                HStack(alignment: .center, spacing: 5) {
                    Text(candidate.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    if isApplying {
                        if isPopoverVisible {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.60)
                                .frame(width: 12, height: 12)
                                .accessibilityHidden(true)
                        }
                    } else if let duration = candidate.duration, duration > 0 {
                        HStack(spacing: 4) {
                            Text(PlaybackProgressMicroBar.formatTime(duration))
                                .font(.system(size: 9.5, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                                .fixedSize()

                            if let deltaBadge = durationDeltaBadge(for: duration) {
                                CandidateMicroBadge(
                                    text: deltaBadge.text,
                                    tint: deltaBadge.tint,
                                    monospacedDigits: true
                                )
                            }
                        }
                    }
                }

                HStack(alignment: .center, spacing: 4) {
                    Text(artistAlbumLine)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    CandidateMicroBadge(
                        text: candidate.provider.displayName,
                        tint: providerTint
                    )

                    if candidate.isInstrumental {
                        CandidateMicroBadge(
                            text: L10n.LyricsPicker.instrumentalBadge,
                            tint: .purple
                        )
                    } else if candidate.hasSyncedLyrics == true {
                        CandidateMicroBadge(
                            text: L10n.LyricsPicker.syncedBadge,
                            tint: .green
                        )
                    } else if candidate.hasSyncedLyrics == false {
                        CandidateMicroBadge(
                            text: L10n.LyricsPicker.plainBadge,
                            tint: nil
                        )
                    }
                }
            }
            .padding(.horizontal, 7.5)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(
            LyricsCandidateRowButtonStyle(
                isHighlighted: isHighlighted,
                isApplying: isApplying,
                isRowDisabled: isDisabled
            )
        )
        .disabled(isDisabled)
        .opacity(isDisabled && !isApplying ? 0.55 : 1.0)
        .animation(LyriftMotion.micro, value: isApplying)
        .animation(LyriftMotion.micro, value: isHighlighted)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isHighlighted ? [.isButton, .isSelected] : .isButton)
    }

    private var artistAlbumLine: String {
        let trimmedArtist = candidate.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedArtist = trimmedArtist.isEmpty ? L10n.MenuBar.unknownArtist : trimmedArtist
        if let rawAlbum = candidate.album?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawAlbum.isEmpty
        {
            return "\(resolvedArtist) · \(rawAlbum)"
        }
        return resolvedArtist
    }

    private func durationDeltaBadge(for candidateDuration: TimeInterval) -> (text: String, tint: Color?)? {
        guard let trackDuration, trackDuration > 0 else { return nil }
        let rawDelta = candidateDuration - trackDuration
        let absDelta = abs(rawDelta)
        let roundedDelta = Int(rawDelta.rounded())

        let text: String
        if roundedDelta == 0 {
            text = "±0s"
        } else if roundedDelta > 0 {
            text = "+\(roundedDelta)s"
        } else {
            text = "\(roundedDelta)s"
        }

        let tint: Color?
        if absDelta <= 3 {
            tint = .green
        } else if absDelta > 4 {
            tint = .orange
        } else {
            tint = nil
        }

        return (text, tint)
    }

    private var providerTint: Color {
        switch candidate.provider {
        case .lrclib: return .blue
        case .netease: return .red
        case .kugou: return .teal
        case .local: return .green
        }
    }
}

private struct LyricsCandidateRowButtonStyle: ButtonStyle {
    let isHighlighted: Bool
    let isApplying: Bool
    let isRowDisabled: Bool

    func makeBody(configuration: Configuration) -> some View {
        RowBody(
            configuration: configuration,
            isHighlighted: isHighlighted,
            isApplying: isApplying,
            isRowDisabled: isRowDisabled
        )
    }

    private struct RowBody: View {
        let configuration: ButtonStyleConfiguration
        let isHighlighted: Bool
        let isApplying: Bool
        let isRowDisabled: Bool

        @State private var isHovered = false
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isMenuBarPopoverVisible) private var isPopoverVisible

        private let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        var body: some View {
            configuration.label
                .background(shape.fill(rowFillColor))
                .overlay(shape.strokeBorder(rowBorderColor, lineWidth: isHighlighted && !isRowDisabled ? 0.85 : 0.5))
                .contentShape(shape)
                .scaleEffect((configuration.isPressed && !isRowDisabled && !reduceMotion) ? 0.985 : 1.0)
                .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: configuration.isPressed)
                .animation(LyriftMotion.micro, value: isHovered)
                .onHover { isHovered = isPopoverVisible && !isRowDisabled && $0 }
                .onChange(of: isPopoverVisible) { _, visible in
                    if !visible && isHovered {
                        isHovered = false
                    }
                }
                .onChange(of: isRowDisabled) { _, disabled in
                    if disabled && isHovered {
                        isHovered = false
                    }
                }
                .onDisappear {
                    if isHovered {
                        isHovered = false
                    }
                }
        }

        private var rowFillColor: Color {
            let dark = colorScheme == .dark
            if isApplying {
                return Color.accentColor.opacity(dark ? 0.20 : 0.13)
            }
            if configuration.isPressed && !isRowDisabled {
                return Color.primary.opacity(dark ? 0.14 : 0.10)
            }
            if isHighlighted && !isRowDisabled {
                return Color.accentColor.opacity(dark ? 0.16 : 0.10)
            }
            if isHovered && !isRowDisabled {
                return Color.primary.opacity(dark ? 0.095 : 0.065)
            }
            return Color.primary.opacity(dark ? 0.03 : 0.025)
        }

        private var rowBorderColor: Color {
            let dark = colorScheme == .dark
            if isApplying {
                return Color.accentColor.opacity(dark ? 0.42 : 0.30)
            }
            if isHighlighted && !isRowDisabled {
                return Color.accentColor.opacity(dark ? 0.52 : 0.40)
            }
            if isHovered && !isRowDisabled {
                return Color.primary.opacity(dark ? 0.16 : 0.12)
            }
            return Color.primary.opacity(dark ? 0.06 : 0.05)
        }
    }
}

private struct CandidateMicroBadge: View {
    let text: String
    let tint: Color?
    var monospacedDigits: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        let fill: Color = tint.map { $0.opacity(dark ? 0.20 : 0.12) }
            ?? Color.primary.opacity(dark ? 0.10 : 0.065)
        let stroke: Color = tint.map { $0.opacity(dark ? 0.34 : 0.24) }
            ?? Color.primary.opacity(dark ? 0.14 : 0.10)
        let foreground: Color = tint ?? .secondary

        badgeText
            .foregroundStyle(foreground)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Capsule(style: .continuous).fill(fill))
            .overlay(Capsule(style: .continuous).strokeBorder(stroke, lineWidth: 0.5))
    }

    @ViewBuilder
    private var badgeText: some View {
        if monospacedDigits {
            Text(text)
                .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
        } else {
            Text(text)
                .font(.system(size: 8.5, weight: .semibold))
        }
    }
}
