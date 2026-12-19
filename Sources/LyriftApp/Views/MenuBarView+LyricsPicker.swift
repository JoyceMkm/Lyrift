import AppKit
import LyriftCore
import SwiftUI

extension MenuBarView {
    // MARK: - 2b. Inline Manual Lyrics Search & Candidate Picker

    var lyricsPickerCard: some View {
        let isApplyingAny = model.applyingCandidateID != nil
        let isSearchDisabled = pickerQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isApplyingAny

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)

                    TextField(L10n.LyricsPicker.searchPlaceholder, text: $pickerQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .focused($isPickerFieldFocused)
                        .onAppear { isPickerFieldFocused = true }
                        .onSubmit {
                            submitPickerSearch()
                        }
                        .disabled(isApplyingAny)

                    if !pickerQuery.isEmpty && !isApplyingAny {
                        Button {
                            pickerQuery = ""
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
                        Text(L10n.LyricsPicker.noResults)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }
            } else {
                cardHairlineDivider

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 3) {
                        ForEach(model.candidateSearchResults) { candidate in
                            LyricsCandidateRow(
                                candidate: candidate,
                                isApplying: model.applyingCandidateID == candidate.id,
                                isDisabled: isApplyingAny,
                                isPopoverVisible: isPopoverVisible
                            ) {
                                let session = pickerSession
                                Task {
                                    let applied = await model.applyLyricsCandidate(candidate)
                                    if applied && pickerSession == session {
                                        closeLyricsPicker()
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 1)
                }
                .frame(height: min(180, CGFloat(model.candidateSearchResults.count) * 46))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lyriftCardSurface(cornerRadius: 11)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.LyricsPicker.title)
    }

    // MARK: - Picker Actions

    func openLyricsPicker() {
        guard canSearchLyrics else { return }
        // Re-opening from a banner while the picker is already open must not discard the user's query.
        guard !isLyricsPickerExpanded else { return }
        let defaultQuery = model.defaultCandidateSearchQuery()
        pickerQuery = defaultQuery
        pickerSession += 1
        withAnimation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy) {
            isLyricsPickerExpanded = true
        }
        if !defaultQuery.isEmpty {
            model.searchLyricsCandidates(query: defaultQuery)
        }
    }

    private func closeLyricsPicker() {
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
        model.searchLyricsCandidates(query: trimmed)
    }
}

// MARK: - Manual Lyrics Candidate Row

private struct LyricsCandidateRow: View {
    let candidate: LyricsSearchCandidate
    let isApplying: Bool
    let isDisabled: Bool
    let isPopoverVisible: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 6) {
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
                        }
                    } else if let duration = candidate.duration, duration > 0 {
                        Text(PlaybackProgressMicroBar.formatTime(duration))
                            .font(.system(size: 9.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                            .fixedSize()
                    }
                }

                HStack(alignment: .center, spacing: 4) {
                    Text(candidate.artist.isEmpty ? L10n.MenuBar.unknownArtist : candidate.artist)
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
            .padding(.vertical, 5.5)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(LyricsCandidateRowButtonStyle(isApplying: isApplying, isRowDisabled: isDisabled))
        .disabled(isDisabled)
        .opacity(isDisabled && !isApplying ? 0.55 : 1.0)
        .animation(LyriftMotion.micro, value: isApplying)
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
    let isApplying: Bool
    let isRowDisabled: Bool

    func makeBody(configuration: Configuration) -> some View {
        RowBody(
            configuration: configuration,
            isApplying: isApplying,
            isRowDisabled: isRowDisabled
        )
    }

    private struct RowBody: View {
        let configuration: ButtonStyleConfiguration
        let isApplying: Bool
        let isRowDisabled: Bool

        @State private var isHovered = false
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        var body: some View {
            configuration.label
                .background(shape.fill(rowFillColor))
                .overlay(shape.strokeBorder(rowBorderColor, lineWidth: 0.5))
                .contentShape(shape)
                .scaleEffect((configuration.isPressed && !isRowDisabled && !reduceMotion) ? 0.985 : 1.0)
                .animation(reduceMotion ? LyriftMotion.micro : LyriftMotion.snappy, value: configuration.isPressed)
                .animation(LyriftMotion.micro, value: isHovered)
                .onHover { isHovered = $0 }
        }

        private var rowFillColor: Color {
            let dark = colorScheme == .dark
            if isApplying {
                return Color.accentColor.opacity(dark ? 0.20 : 0.13)
            }
            if configuration.isPressed && !isRowDisabled {
                return Color.primary.opacity(dark ? 0.14 : 0.10)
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

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        let fill: Color = tint.map { $0.opacity(dark ? 0.20 : 0.12) }
            ?? Color.primary.opacity(dark ? 0.10 : 0.065)
        let stroke: Color = tint.map { $0.opacity(dark ? 0.34 : 0.24) }
            ?? Color.primary.opacity(dark ? 0.14 : 0.10)
        let foreground: Color = tint ?? .secondary

        Text(text)
            .font(.system(size: 8.5, weight: .semibold))
            .foregroundStyle(foreground)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Capsule(style: .continuous).fill(fill))
            .overlay(Capsule(style: .continuous).strokeBorder(stroke, lineWidth: 0.5))
    }
}
