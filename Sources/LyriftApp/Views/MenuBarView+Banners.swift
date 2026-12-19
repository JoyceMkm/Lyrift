import LyriftCore
import SwiftUI

extension MenuBarView {
    // MARK: - 5. Alert & Update Banners

    func updateAvailableBanner(_ release: ReleaseInfo) -> some View {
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

    func updateProgressBanner(_ stage: UpdateInstallStage) -> some View {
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

    func updateFailedBanner(_ message: String) -> some View {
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
                        .help(message)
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

    var permissionBanner: some View {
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

    func bridgeErrorBanner(_ errorMessage: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.red)
                    .padding(.top, 1)
                    .accessibilityHidden(true)

                Text(errorMessage)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(errorMessage)
            }

            HStack(spacing: 6) {
                Button(L10n.MenuBar.retry) {
                    model.retryAutomationPermission()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)

                Spacer()

                Button(L10n.MenuBar.dismiss) {
                    model.dismissBridgeError()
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

    func lyricsFailedBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.top, 1)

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
            }

            HStack(spacing: 6) {
                Button(L10n.MenuBar.retry) {
                    model.reloadCurrentLyrics()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)

                if canSearchLyrics {
                    Button {
                        openLyricsPicker()
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(L10n.LyricsPicker.searchButton)
                        }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .help(L10n.LyricsPicker.buttonHelp)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lyriftCardSurface(cornerRadius: 10, tint: .orange)
    }

    var lyricsNotFoundBanner: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "text.magnifyingglass")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)

            Text(L10n.LyricsPicker.noResults)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            Button {
                openLyricsPicker()
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(L10n.LyricsPicker.searchButton)
                }
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .help(L10n.LyricsPicker.buttonHelp)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lyriftCardSurface(cornerRadius: 10)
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
}
