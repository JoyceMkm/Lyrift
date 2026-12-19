import Foundation
import os

public enum AppLanguage: String, Equatable, Hashable, CaseIterable, Sendable {
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    /// Resolves the app language from ordered preferred language identifiers.
    /// Picks the first matching supported language (`zh*` -> `.simplifiedChinese`, `en*` -> `.english`),
    /// falling back to `.english` if none match.
    public static func resolve(preferredLanguages: [String] = Locale.preferredLanguages) -> AppLanguage {
        for identifier in preferredLanguages {
            let normalized = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalized.hasPrefix("zh") {
                return .simplifiedChinese
            }
            if normalized.hasPrefix("en") {
                return .english
            }
        }
        return .english
    }
}

/// Zero-crash bilingual (`en` + `zh-Hans`) localization helper with deterministic test override support.
public enum L10n {
    private static let overrideLock = OSAllocatedUnfairLock<AppLanguage?>(initialState: nil)

    /// Optional explicit language override (primarily for deterministic unit tests).
    public static var overrideLanguage: AppLanguage? {
        get { overrideLock.withLock { $0 } }
        set { overrideLock.withLock { $0 = newValue } }
    }

    /// Resolved once per launch: macOS apps pick up a language change on relaunch, so re-reading
    /// `Locale.preferredLanguages` for every string rendered in a view body is wasted work.
    private static let systemLanguage = AppLanguage.resolve()

    public static var currentLanguage: AppLanguage {
        overrideLanguage ?? systemLanguage
    }

    public static func text(en: String, zhHans: String, language: AppLanguage? = nil) -> String {
        switch language ?? currentLanguage {
        case .english:
            return en
        case .simplifiedChinese:
            return zhHans
        }
    }

    public static func withLanguage<T>(_ language: AppLanguage?, _ body: () throws -> T) rethrows -> T {
        let previous = overrideLanguage
        overrideLanguage = language
        defer { overrideLanguage = previous }
        return try body()
    }

    // MARK: - Lyrics Providers

    public enum Providers {
        public static var lrclib: String { "LRCLIB" }
        public static var netease: String { text(en: "NetEase Music", zhHans: "网易云音乐") }
        public static var kugou: String { text(en: "Kugou", zhHans: "酷狗音乐") }
        public static var local: String { text(en: "Local LRC", zhHans: "本地歌词") }
    }

    // MARK: - Core Models

    public enum Models {
        public static var displayModeDualLine: String { text(en: "Dual Line", zhHans: "双行") }
        public static var displayModeSingleLine: String { text(en: "Single Line", zhHans: "单行") }

        public static var backdropFrostedPill: String { text(en: "Frosted", zhHans: "毛玻璃") }
        public static var backdropShadowTextOnly: String { text(en: "No Backdrop", zhHans: "无背景") }

        public static var textEffectNone: String { text(en: "None", zhHans: "无") }
        public static var textEffectSoftShadow: String { text(en: "Soft Shadow", zhHans: "轻阴影") }
        public static var textEffectCrispOutline: String { text(en: "Outline", zhHans: "细描边") }

        public static var providerNetEaseFirst: String { text(en: "NetEase First", zhHans: "网易云优先") }
        public static var providerLRCLIBOnly: String { text(en: "LRCLIB Only", zhHans: "仅 LRCLIB") }

        public static var fontRounded: String { text(en: "Rounded", zhHans: "圆体") }
        public static var fontSystem: String { text(en: "System", zhHans: "系统默认") }
        public static var fontPingFang: String { text(en: "PingFang", zhHans: "苹方") }
        public static var fontSerif: String { text(en: "Serif", zhHans: "衬线") }
        public static var fontMonospaced: String { text(en: "Monospaced", zhHans: "等宽") }

        public static var weightRegular: String { text(en: "Regular", zhHans: "常规") }
        public static var weightMedium: String { text(en: "Medium", zhHans: "中等") }
        public static var weightSemibold: String { text(en: "Semibold", zhHans: "半粗") }
        public static var weightBold: String { text(en: "Bold", zhHans: "粗体") }

        public static var colorPureWhite: String { text(en: "White", zhHans: "白色") }
        public static var colorWarmGold: String { text(en: "Warm Gold", zhHans: "暖黄") }
        public static var colorMintGreen: String { text(en: "Mint", zhHans: "翠绿") }
        public static var colorSkyBlue: String { text(en: "Sky Blue", zhHans: "天蓝") }
        public static var colorSoftPink: String { text(en: "Soft Pink", zhHans: "浅粉") }

    }

    // MARK: - Style Presets

    public enum Presets {
        public static var sectionTitle: String { text(en: "Style Presets", zhHans: "风格预设") }
        public static var restoreDefaults: String { text(en: "Restore Defaults", zhHans: "恢复默认") }
        public static var custom: String { text(en: "Custom", zhHans: "自定义") }

        public static var frostedGlassTitle: String { text(en: "Frosted Glass", zhHans: "通透毛玻璃") }
        public static var frostedGlassSubtitle: String {
            text(en: "Translucent Apple Music glass", zhHans: "细腻通透的原生毛玻璃")
        }

        public static var cinemaSubtitleTitle: String { text(en: "Cinema", zhHans: "电影字幕") }
        public static var cinemaSubtitleSubtitle: String {
            text(en: "Crisp outlined film captions", zhHans: "清晰描边的影院字幕")
        }

        public static var minimalFloatTitle: String { text(en: "Minimal", zhHans: "极简悬浮") }
        public static var minimalFloatSubtitle: String {
            text(en: "Airy floating text, no backdrop", zhHans: "无背景轻盈悬浮文字")
        }

        public static var warmVinylTitle: String { text(en: "Warm Vinyl", zhHans: "黑胶暖金") }
        public static var warmVinylSubtitle: String {
            text(en: "Warm gold serif tones", zhHans: "复古暖金衬线质感")
        }

        public static var coolMistTitle: String { text(en: "Cool Mist", zhHans: "冰雾蓝调") }
        public static var coolMistSubtitle: String {
            text(en: "Airy ice-blue frosted pill", zhHans: "清透冰蓝轻柔胶囊")
        }

        public static var lightFrostedTitle: String { text(en: "Light Frosted", zhHans: "浅色磨砂") }
        public static var lightFrostedSubtitle: String {
            text(en: "Crisp ink on bright glass", zhHans: "亮色磨砂配深墨字")
        }
    }

    // MARK: - Core Errors

    public enum Errors {
        public static var spotifyNotRunning: String {
            text(en: "Spotify is not running", zhHans: "Spotify 未运行")
        }

        public static var automationPermissionDenied: String {
            text(
                en: "Automation permission is required to read Spotify playback.",
                zhHans: "需要「自动化」权限以读取 Spotify 进度。"
            )
        }

        public static func spotifyConnectionError(_ message: String) -> String {
            text(
                en: "Spotify connection error: \(message)",
                zhHans: "Spotify 连接异常：\(message)"
            )
        }

        public static func providerHTTPError(provider: String, statusCode: Int) -> String {
            "\(provider) HTTP \(statusCode)"
        }

        public static func providerAPIError(provider: String, code: Int, message: String?) -> String {
            if let message, !message.isEmpty {
                return text(
                    en: "\(provider) API error (\(code)): \(message)",
                    zhHans: "\(provider) API 错误 (\(code)): \(message)"
                )
            }
            return text(
                en: "\(provider) API error (\(code))",
                zhHans: "\(provider) API 错误 (\(code))"
            )
        }

        public static func providerTimedOut(provider: String) -> String {
            text(
                en: "\(provider) did not respond in time",
                zhHans: "\(provider) 响应超时"
            )
        }

        public static func providerInvalidResponse(provider: String) -> String {
            text(
                en: "\(provider) returned an invalid response",
                zhHans: "\(provider) 返回了无效响应"
            )
        }

        public static var invalidRepository: String {
            text(
                en: "Invalid update repository format; expected owner/repo (e.g. JoyceMkm/Lyrift).",
                zhHans: "更新仓库格式无效，应为 owner/repo（例如 JoyceMkm/Lyrift）"
            )
        }

        public static var noReleasePublished: String {
            text(
                en: "No releases have been published yet.",
                zhHans: "仓库尚未发布任何 Release"
            )
        }

        public static func updateHTTPError(_ code: Int) -> String {
            text(
                en: "Failed to check for updates (HTTP \(code)).",
                zhHans: "检查更新失败（HTTP \(code)）"
            )
        }

        public static func invalidReleaseVersion(_ tag: String) -> String {
            text(
                en: "Could not parse latest version tag: \(tag)",
                zhHans: "无法解析最新版本号：\(tag)"
            )
        }

        public static var missingDownloadAsset: String {
            text(
                en: "No compatible .dmg installer was found for this Mac architecture.",
                zhHans: "最新 Release 中未找到适配当前架构的 .dmg 安装包"
            )
        }

        public static func untrustedDownloadURL(_ url: String) -> String {
            text(
                en: "Update aborted: untrusted download URL (\(url)).",
                zhHans: "安装包下载地址不受信任，已中止更新：\(url)"
            )
        }

        public static var missingChecksumAsset: String {
            text(
                en: "Auto-update aborted: missing matching .sha256 checksum file.",
                zhHans: "最新 Release 缺少与安装包匹配的 .sha256 校验文件，已中止自动安装"
            )
        }

        public static func checksumDownloadFailed(_ code: Int) -> String {
            text(
                en: "Failed to download SHA256 checksum (HTTP \(code)); installation aborted.",
                zhHans: "下载 SHA256 校验文件失败（HTTP \(code)），已中止安装"
            )
        }

        public static var invalidChecksumFormat: String {
            text(
                en: "Invalid SHA256 checksum file format; installation aborted.",
                zhHans: "SHA256 校验文件格式无效，已中止安装"
            )
        }

        public static var checksumMismatch: String {
            text(
                en: "Installer SHA256 verification failed; installation aborted.",
                zhHans: "安装包 SHA256 校验失败，已中止安装"
            )
        }

        public static var invalidPublicKey: String {
            text(
                en: "Built-in Ed25519 public key is invalid; cannot verify installer signature.",
                zhHans: "内置 Ed25519 公钥配置无效，无法验证安装包签名"
            )
        }

        public static var missingSignatureAsset: String {
            text(
                en: "Missing Ed25519 signature file (.sig); installation aborted.",
                zhHans: "最新 Release 缺少 Ed25519 签名文件（.sig），已中止安装"
            )
        }

        public static func signatureDownloadFailed(_ code: Int) -> String {
            text(
                en: "Failed to download Ed25519 signature (HTTP \(code)); installation aborted.",
                zhHans: "下载 Ed25519 签名文件失败（HTTP \(code)），已中止安装"
            )
        }

        public static var invalidSignatureFormat: String {
            text(
                en: "Invalid Ed25519 signature format; installation aborted.",
                zhHans: "Ed25519 签名文件格式无效，已中止安装"
            )
        }

        public static var invalidSignature: String {
            text(
                en: "Installer Ed25519 digital signature verification failed; installation aborted.",
                zhHans: "安装包 Ed25519 数字签名校验失败，已中止安装"
            )
        }

        public static var appTranslocated: String {
            text(
                en: "Move Lyrift.app to Applications, then update. macOS is running it from a temporary location.",
                zhHans: "请先将 Lyrift.app 移至「应用程序」文件夹再更新。macOS 当前在临时位置运行它"
            )
        }

        public static var notInstalledAsAppBundle: String {
            text(
                en: "Not running from a .app bundle; automatic replacement is unavailable.",
                zhHans: "当前不是从 .app 包运行，无法直接覆盖更新"
            )
        }

        public static func bundleNotWritable(_ path: String) -> String {
            text(
                en: "No write permission to replace app bundle: \(path)",
                zhHans: "没有覆盖写入权限：\(path)"
            )
        }

        public static func mountFailed(_ message: String) -> String {
            text(
                en: "Failed to mount installer DMG: \(message)",
                zhHans: "挂载安装包失败：\(message)"
            )
        }

        public static var appNotFoundInDMG: String {
            text(
                en: "Lyrift.app was not found inside the downloaded DMG.",
                zhHans: "安装包内未找到 Lyrift.app"
            )
        }

        public static func bundleIdentifierMismatch(_ found: String) -> String {
            text(
                en: "Installer bundle identifier mismatch (\(found)); replacement aborted.",
                zhHans: "安装包签名标识不匹配（\(found)），已中止覆盖"
            )
        }

        public static func codeSignatureVerificationFailed(_ message: String) -> String {
            text(
                en: "Installer code signature verification failed: \(message)",
                zhHans: "安装包代码签名完整性校验失败：\(message)"
            )
        }

        public static func installFailed(_ message: String) -> String {
            text(
                en: "Update installation failed: \(message)",
                zhHans: "更新安装失败：\(message)"
            )
        }
    }

    // MARK: - Floating Overlay UI

    public enum Overlay {
        public static var waitingForSpotify: String { text(en: "Waiting for Spotify", zhHans: "等待 Spotify 播放") }
        public static var instrumentalTitle: String { text(en: "♪ Instrumental", zhHans: "♪ 纯音乐") }
        public static var dragToMoveHint: String {
            text(en: "Drag to move · Double-click for Settings", zhHans: "拖动调整位置 · 双击打开设置")
        }
        public static var searchingLyrics: String { text(en: "Searching for lyrics…", zhHans: "搜索歌词中…") }
        public static var noSyncedLyrics: String { text(en: "No synced lyrics", zhHans: "无同步歌词") }
        public static var plainLyricsNotice: String { text(en: "No timed lyrics available", zhHans: "无时间轴歌词") }
        public static var lyricsFetchFailedHint: String {
            text(en: "Lyrics fetch failed — click Retry", zhHans: "歌词获取失败，可点击重试")
        }
        /// While click-through is on the overlay shows no buttons and ignores clicks.
        public static var lyricsFetchFailedLockedHint: String {
            text(en: "Lyrics fetch failed — retry from the menu bar", zhHans: "歌词获取失败，可在菜单栏重试")
        }
        public static var podcastStatus: String { text(en: "Podcast — lyrics unavailable", zhHans: "播客内容，无歌词") }
        public static var advertisementStatus: String { text(en: "Advertisement", zhHans: "广告播放中") }
        public static var nonMusicStatus: String { text(en: "Lyrics unavailable", zhHans: "非音乐内容") }

        public static var previousTrackHelp: String { text(en: "Previous Track", zhHans: "上一首") }
        public static var pauseHelp: String { text(en: "Pause", zhHans: "暂停") }
        public static var playHelp: String { text(en: "Play", zhHans: "播放") }
        public static var nextTrackHelp: String { text(en: "Next Track", zhHans: "下一首") }
        public static var retryLyricsHelp: String { text(en: "Retry Lyrics", zhHans: "重试获取歌词") }
        public static var decreaseFontSizeHelp: String { text(en: "Decrease Font Size (⌘-)", zhHans: "缩小 (⌘-)") }
        public static var increaseFontSizeHelp: String { text(en: "Increase Font Size (⌘+)", zhHans: "放大 (⌘+)") }
        public static var delayLyricsHelp: String { text(en: "Delay lyrics by 0.1s (⇧ 0.5s)", zhHans: "歌词延后 0.1 秒（按住 ⇧ 为 0.5 秒）") }
        public static var resetOffsetHelp: String { text(en: "Reset timing offset", zhHans: "重置时间偏移") }
        public static var advanceLyricsHelp: String { text(en: "Advance lyrics by 0.1s (⇧ 0.5s)", zhHans: "歌词提前 0.1 秒（按住 ⇧ 为 0.5 秒）") }
        public static var openSettingsHelp: String { text(en: "Settings (⌘,)", zhHans: "设置 (⌘,)") }
        public static var unlockClickThroughHelp: String { text(en: "Turn off click-through", zhHans: "关闭鼠标穿透") }
        public static var lockClickThroughHelp: String { text(en: "Lock click-through", zhHans: "锁定鼠标穿透") }
    }

    // MARK: - Menu Bar UI

    public enum MenuBar {
        public static var hideOverlayHelp: String { text(en: "Hide Floating Lyrics", zhHans: "隐藏悬浮歌词") }
        public static var showOverlayHelp: String { text(en: "Show Floating Lyrics", zhHans: "显示悬浮歌词") }
        public static var permissionTitle: String { text(en: "Spotify Automation Required", zhHans: "需要 Spotify 自动化权限") }
        public static var permissionSubtitle: String {
            text(en: "Needed to read playback progress and control Spotify.", zhHans: "用于读取播放进度及播控。")
        }
        public static var openSystemSettings: String { text(en: "Open Settings", zhHans: "前往设置") }
        public static var retry: String { text(en: "Retry", zhHans: "重试") }
        public static var dismiss: String { text(en: "Dismiss", zhHans: "关闭") }

        public static var unknownArtist: String { text(en: "Unknown Artist", zhHans: "未知歌手") }
        public static var notPlaying: String { text(en: "Not Playing", zhHans: "未在播放") }
        public static var spotifyNotRunning: String { text(en: "Spotify Not Running", zhHans: "Spotify 未运行") }
        public static var autoSyncHint: String {
            text(en: "Lyrics sync automatically during playback", zhHans: "播放后自动同步歌词")
        }
        public static var reloadLyricsHelp: String { text(en: "Refetch lyrics", zhHans: "重新匹配歌词") }
        public static var restoreAutomaticLyricsHelp: String {
            text(en: "Forget manual choice and match automatically", zhHans: "放弃手动选择，恢复自动匹配")
        }
        public static var resetOffsetHelp: String { text(en: "Click to reset offset", zhHans: "点击归零") }

        public static var holdOptionToDrag: String { text(en: "Hover & hold ⌥ to interact", zhHans: "悬停按住 ⌥ 可拖动") }
        public static var fontSize: String { text(en: "Font Size", zhHans: "字号") }
        public static var resetFontSizeHelp: String { text(en: "Reset Font Size (⌘0)", zhHans: "重置字号 (⌘0)") }

        public static var centerOverlay: String { text(en: "Center", zhHans: "居中") }
        public static var settingsShortcut: String { text(en: "Settings ⌘,", zhHans: "设置 ⌘,") }
        public static var quit: String { text(en: "Quit", zhHans: "退出") }

        public static var sourceIdle: String { text(en: "Idle", zhHans: "待机") }
        public static var sourceLoading: String { text(en: "Searching…", zhHans: "搜索中…") }
        public static var sourceNotFound: String { text(en: "No Lyrics", zhHans: "无歌词") }
        public static var sourceFailed: String { text(en: "Fetch Failed", zhHans: "获取失败") }
        public static var sourcePodcast: String { text(en: "Podcast", zhHans: "播客") }
        public static var sourceAdvertisement: String { text(en: "Advertisement", zhHans: "广告") }
        public static var sourceNonMusic: String { text(en: "Non-music", zhHans: "非音乐") }

        public static var tagInstrumental: String { text(en: "Instrumental", zhHans: "纯音乐") }
        public static var tagBilingual: String { text(en: "Bilingual", zhHans: "双语") }
        public static var tagCached: String { text(en: "Cached", zhHans: "缓存") }
        public static var tagManual: String { text(en: "Pinned", zhHans: "已手动固定") }
        public static var tagPlain: String { text(en: "Plain", zhHans: "纯文本") }
        public static var tagKaraoke: String { text(en: "Word-Sync", zhHans: "逐字") }
        public static var tagRomaji: String { text(en: "Romaji", zhHans: "注音") }

        public static var fullLyricsButton: String { text(en: "Full Lyrics", zhHans: "全文歌词") }
        public static var importLRCButton: String { text(en: "Import .lrc…", zhHans: "导入 .lrc…") }
        public static var exportLRCButton: String { text(en: "Export .lrc…", zhHans: "导出 .lrc…") }
        public static func durationMismatchWarning(_ seconds: Int) -> String {
            text(
                en: "Track length differs by \(seconds)s",
                zhHans: "与当前曲目时长相差 \(seconds) 秒"
            )
        }

        public static var lyricsFailedBannerTitle: String { text(en: "Couldn't load lyrics", zhHans: "歌词获取失败") }

        public static var statusPlaying: String { text(en: "Playing", zhHans: "播放中") }
        public static var statusPaused: String { text(en: "Paused", zhHans: "已暂停") }
        public static var statusIdle: String { text(en: "Idle", zhHans: "待机") }

        public static var tileLyricsVisible: String { text(en: "Lyrics", zhHans: "悬浮歌词") }
        public static var tileLyricsOn: String { text(en: "Visible", zhHans: "已显示") }
        public static var tileLyricsOff: String { text(en: "Hidden", zhHans: "已隐藏") }
        public static var tileClickThrough: String { text(en: "Click-Through", zhHans: "鼠标穿透") }
        public static var tileLocked: String { text(en: "Locked · ⌥ Drag", zhHans: "已锁定 · ⌥ 拖动") }
        public static var tileUnlocked: String { text(en: "Draggable", zhHans: "可拖动") }

        public static var syncOffset: String { text(en: "Timing Offset", zhHans: "时间偏移") }
        public static var translationShort: String { text(en: "Translation", zhHans: "翻译") }
        public static var checkUpdatesHelp: String { text(en: "Check for Updates", zhHans: "检查更新") }
        public static var openSettingsHelp: String { text(en: "Settings (⌘,)", zhHans: "偏好设置 (⌘,)") }
        public static var playbackProgress: String { text(en: "Playback progress", zhHans: "播放进度") }
        public static func playbackProgressValue(_ elapsed: String, _ total: String) -> String {
            text(en: "\(elapsed) of \(total)", zhHans: "\(elapsed) / \(total)")
        }
        public static var moreActionsHelp: String { text(en: "Lyrics Actions", zhHans: "更多歌词操作") }
        public static var translationUnavailable: String {
            text(en: "No translation in current lyrics", zhHans: "当前歌词无翻译")
        }
    }

    // MARK: - Software Updates UI

    public enum Update {
        public static func newVersionFound(_ tag: String) -> String {
            text(en: "Update Available: \(tag)", zhHans: "发现新版本 \(tag)")
        }
        public static var oneClickInstallSubtitle: String {
            text(en: "Download, install, and relaunch automatically", zhHans: "支持一键下载覆盖重启")
        }
        public static var manualDownloadSubtitle: String {
            text(en: "Download manually from GitHub Releases", zhHans: "需前往发布页手动下载")
        }
        public static var updateButton: String { text(en: "Update", zhHans: "更新") }
        public static var updateAndRestartButton: String { text(en: "Update & Restart", zhHans: "更新并重启") }
        public static var openReleasePageButton: String { text(en: "Open Release Page", zhHans: "打开发布页") }
        public static var viewReleasePageButton: String { text(en: "Release Page", zhHans: "查看发布页") }
        public static var updatingStatus: String { text(en: "Updating…", zhHans: "更新中…") }
        public static var checkingStatus: String { text(en: "Checking for updates…", zhHans: "正在检查…") }
        public static func upToDateStatus(_ version: String) -> String {
            text(en: "Up to date (\(version))", zhHans: "已是最新版本（\(version)）")
        }
        public static func availableStatus(_ tag: String) -> String {
            text(en: "New version \(tag) available", zhHans: "有新版本 \(tag)")
        }
        public static var updateFailedTitle: String { text(en: "Update Failed", zhHans: "更新失败") }

        public static func stageDownloading(_ percent: Int) -> String {
            text(en: "Downloading update… \(percent)%", zhHans: "正在下载更新… \(percent)%")
        }
        public static var stageVerifying: String { text(en: "Verifying checksum…", zhHans: "正在校验安装包…") }
        public static var stageMounting: String { text(en: "Opening installer…", zhHans: "正在打开安装包…") }
        public static var stagePreparingSwap: String { text(en: "Replacing app…", zhHans: "正在替换应用…") }
        public static var stageReadyToRelaunch: String { text(en: "Relaunching Lyrift…", zhHans: "正在重启 Lyrift…") }
    }

    // MARK: - Settings UI

    public enum Settings {
        public static var tabAppearance: String { text(en: "Appearance", zhHans: "外观") }
        public static var tabOverlay: String { text(en: "Overlay", zhHans: "悬浮窗") }
        public static var tabGeneral: String { text(en: "General", zhHans: "通用") }

        public static var wallpaperDark: String { text(en: "Dark", zhHans: "深色") }
        public static var wallpaperLight: String { text(en: "Light", zhHans: "浅色") }
        public static var wallpaperAurora: String { text(en: "Aurora", zhHans: "渐变") }
        public static var wallpaperStudio: String { text(en: "Studio", zhHans: "纯黑") }

        public static var sectionTypography: String { text(en: "Typography", zhHans: "文字") }
        public static var font: String { text(en: "Font", zhHans: "字体") }
        public static var weight: String { text(en: "Weight", zhHans: "字重") }
        public static var size: String { text(en: "Size", zhHans: "大小") }

        public static var sectionColorsAndStyle: String { text(en: "Colors & Style", zhHans: "色彩与样式") }
        public static var primaryLyric: String { text(en: "Primary Lyric", zhHans: "主歌词") }
        public static var secondaryLyric: String { text(en: "Secondary / Translation", zhHans: "副歌词 / 翻译") }
        public static var lines: String { text(en: "Layout", zhHans: "行数") }
        public static var backdrop: String { text(en: "Backdrop", zhHans: "背景") }
        public static var textEffect: String { text(en: "Text Effect", zhHans: "文字效果") }
        public static var showTranslation: String { text(en: "Show Translation", zhHans: "显示翻译") }
        public static var showRomanization: String { text(en: "Show Pronunciation (Romaji)", zhHans: "显示注音（罗马音）") }
        public static var karaokeHighlight: String { text(en: "Word / Line Karaoke Sweep", zhHans: "逐字 / 逐行卡拉 OK 高亮") }
        public static var opacity: String { text(en: "Opacity", zhHans: "不透明度") }
        public static var maxWidth: String { text(en: "Max Width", zhHans: "最大宽度") }

        public static var sectionWindow: String { text(en: "Window", zhHans: "窗口") }
        public static var clickThrough: String { text(en: "Click-Through", zhHans: "鼠标穿透") }
        public static var clickThroughHint: String {
            text(en: "Hover over lyrics and hold ⌥ to drag or adjust", zhHans: "悬停歌词并按住 ⌥ 可随时拖动或调整")
        }
        public static var fadeOnHover: String { text(en: "Fade When Cursor Approaches", zhHans: "鼠标靠近时自动淡化") }
        public static var fadeOnHoverHint: String {
            text(
                en: "Gently fades locked lyrics so you can read or click underneath",
                zhHans: "锁定穿透时鼠标移入自动半透明避让，按住 ⌥ 立即恢复"
            )
        }
        public static var hoverOpacity: String { text(en: "Fade Opacity", zhHans: "淡化透明度") }
        public static var showInMenuBar: String { text(en: "Show Lyrics in Menu Bar", zhHans: "在菜单栏显示实时歌词") }
        public static var menuBarMaxWidth: String { text(en: "Menu Bar Lyrics Width", zhHans: "菜单栏歌词最大宽度") }
        public static var showOverFullscreen: String { text(en: "Show Over Fullscreen Apps", zhHans: "全屏时置顶") }
        public static var hideWhenPaused: String { text(en: "Hide When Paused", zhHans: "暂停时隐藏") }
        public static var hideWhenPausedInactiveHint: String {
            text(en: "Only applies while Click-Through is on", zhHans: "仅在开启鼠标穿透时生效")
        }
        public static var windowPosition: String { text(en: "Window Position", zhHans: "窗口位置") }
        public static var center: String { text(en: "Center", zhHans: "居中") }

        public static var sectionLyrics: String { text(en: "Lyrics", zhHans: "词库") }
        public static var lyricsSource: String { text(en: "Source", zhHans: "歌词源") }
        public static var providerAuto: String { text(en: "Auto (Multi-Source)", zhHans: "自动（多词库）") }
        public static var providerKugouFirst: String { text(en: "Kugou First", zhHans: "酷狗优先") }
        public static var globalOffset: String { text(en: "Global Audio Offset", zhHans: "全局音频延迟补偿") }
        public static var globalOffsetHint: String {
            text(
                en: "Compensates Bluetooth / AirPods latency across all tracks",
                zhHans: "全局补偿蓝牙耳机 / AirPods 音频延迟"
            )
        }
        public static var localCache: String { text(en: "Local Cache", zhHans: "本地缓存") }
        public static func cachedTrackCount(_ count: Int) -> String {
            text(
                en: count == 1 ? "1 track cached" : "\(count) tracks cached",
                zhHans: "已缓存 \(count) 首"
            )
        }
        public static var clear: String { text(en: "Clear", zhHans: "清空") }

        public static var autoCheckUpdates: String {
            text(en: "Check Automatically (Launch & Daily)", zhHans: "自动检查更新（启动与每日）")
        }

        public static var sectionShortcuts: String { text(en: "Shortcuts", zhHans: "快捷键") }
        public static var globalHotkeys: String { text(en: "Global Keyboard Shortcuts", zhHans: "全局快捷键") }
        public static var globalHotkeysHint: String {
            text(
                en: "Works across all apps without Accessibility permission",
                zhHans: "无需辅助功能权限，在任意应用中均可直接触发"
            )
        }
        public static var hotkeyToggleOverlay: String { text(en: "Show / Hide Lyrics", zhHans: "显示 / 隐藏悬浮歌词") }
        public static var hotkeyToggleLock: String { text(en: "Lock / Unlock Click-Through", zhHans: "锁定 / 解锁鼠标穿透") }
        public static var hotkeyOffsetAdjust: String { text(en: "Nudge Timing Offset (±0.1s)", zhHans: "微调时间轴偏移 (±0.1s)") }
        public static var hotkeyOffsetReset: String { text(en: "Reset Timing Offset", zhHans: "重置时间轴偏移") }
        public static var hotkeyFullLyrics: String { text(en: "Open Full Lyrics Reader", zhHans: "打开全文歌词窗口") }
        public static var shortcutSettingsTabs: String { text(en: "Switch Settings Tabs", zhHans: "切换设置标签页") }
        public static var shortcutPreferences: String { text(en: "Settings", zhHans: "偏好设置") }
        public static var shortcutFontSize: String {
            text(en: "Increase / Decrease / Reset Font Size", zhHans: "放大 / 缩小 / 重置字号")
        }
        public static var shortcutTemporaryDrag: String {
            text(en: "Temporarily Interact with Lyrics", zhHans: "临时交互 / 拖动歌词")
        }
        public static var shortcutCloseWindow: String {
            text(en: "Close Window", zhHans: "关闭窗口")
        }
        public static var shortcutQuitApp: String { text(en: "Quit Lyrift", zhHans: "退出 Lyrift") }
        public static var shortcutHoldOption: String { text(en: "Hold ⌥", zhHans: "按住 ⌥") }

        public static var previewSamplePrimary: String {
            text(en: "When the night has come", zhHans: "晚风吹过窗台")
        }
        public static var previewSampleSecondary: String {
            text(en: "And the land is dark", zhHans: "When the night has come")
        }
        public static var previewSampleTranslation: String {
            text(en: "当夜幕悄然降临", zhHans: "When the night has come")
        }
        public static var previewSampleRomanization: String {
            text(en: "yoru no kaze ga fuku", zhHans: "Wan feng chui guo chuang tai")
        }

        public static var sectionSystem: String { text(en: "System", zhHans: "系统") }
        public static var launchAtLogin: String { text(en: "Launch at Login", zhHans: "开机自动启动") }
        public static var launchAtLoginRequiresApproval: String {
            text(
                en: "Needs approval in System Settings → Login Items",
                zhHans: "需在「系统设置 → 登录项」中允许"
            )
        }
        public static var launchAtLoginUnbundledHint: String {
            text(
                en: "Available when running from installed Lyrift.app",
                zhHans: "需从已安装的 Lyrift.app 运行以启用"
            )
        }
        public static var openLoginItems: String { text(en: "Open Login Items", zhHans: "打开登录项") }
        public static var shortcutsFocusedNote: String {
            text(
                en: "⌘ shortcuts apply while a Lyrift window is focused",
                zhHans: "⌘ 快捷键在 Lyrift 窗口聚焦时生效"
            )
        }
        public static var offsetsPreservedNote: String {
            text(
                en: "Clearing keeps per-track timing offsets and lyrics you chose manually",
                zhHans: "清空后仍保留单曲时间偏移和手动选择的歌词"
            )
        }
        public static var sectionAboutUpdate: String { text(en: "Software Update", zhHans: "软件更新") }
        public static var checkNow: String { text(en: "Check Now", zhHans: "立即检查") }
    }

    // MARK: - Manual Lyrics Picker UI

    public enum LyricsPicker {
        public static var buttonHelp: String { text(en: "Search Lyrics Manually", zhHans: "手动搜索歌词") }
        public static var title: String { text(en: "Choose Lyrics", zhHans: "选择歌词") }
        public static var searchPlaceholder: String { text(en: "Song title or artist…", zhHans: "输入歌名或歌手…") }
        public static var searchButton: String { text(en: "Search", zhHans: "搜索") }
        public static var searching: String { text(en: "Searching lyrics…", zhHans: "正在搜索歌词…") }
        public static var noResults: String { text(en: "No matching lyrics found", zhHans: "未找到匹配的歌词") }
        public static var syncedBadge: String { text(en: "Synced", zhHans: "同步") }
        public static var plainBadge: String { text(en: "Plain", zhHans: "纯文本") }
        public static var instrumentalBadge: String { text(en: "Instrumental", zhHans: "纯音乐") }
        public static var close: String { text(en: "Close", zhHans: "关闭") }
        public static var applyError: String { text(en: "Couldn't load the selected lyrics.", zhHans: "加载所选歌词失败。") }
    }

    // MARK: - Full Lyrics Reader UI

    public enum FullLyrics {
        public static var windowTitle: String { text(en: "Lyrics", zhHans: "全文歌词") }
        public static var syncToCurrent: String { text(en: "Follow Playback", zhHans: "跟随当前播放") }
        public static var clickToSeekHint: String { text(en: "Click any line to jump playback", zhHans: "点击任意歌词行可跳转播放进度") }
        public static var copyAll: String { text(en: "Copy All", zhHans: "复制全文") }
        public static var copyLine: String { text(en: "Copy Line", zhHans: "复制该行") }
        public static var copiedToast: String { text(en: "Copied", zhHans: "已复制") }
        public static var importedToast: String { text(en: "Imported .lrc", zhHans: "已导入 .lrc") }
        public static var exportedToast: String { text(en: "Exported .lrc", zhHans: "已导出 .lrc") }
        public static var importFailed: String { text(en: "Couldn't import .lrc file.", zhHans: "导入 .lrc 文件失败。") }
        public static var exportFailed: String { text(en: "Couldn't export .lrc file.", zhHans: "导出 .lrc 文件失败。") }
        public static var emptyTitle: String { text(en: "No Lyrics Available", zhHans: "暂无可显示的歌词") }
    }

    // MARK: - First-Run Onboarding UI

    public enum Onboarding {
        public static var windowTitle: String { text(en: "Welcome to Lyrift", zhHans: "欢迎使用 Lyrift") }
        public static var subtitle: String {
            text(
                en: "Lightweight native floating lyrics for Spotify on macOS",
                zhHans: "轻量、原生的 macOS Spotify 桌面悬浮歌词"
            )
        }
        public static var stepPermissionTitle: String { text(en: "Connect to Spotify", zhHans: "连接 Spotify 播控权限") }
        public static var stepPermissionDesc: String {
            text(
                en: "Allow Automation when prompted so Lyrift can sync playback.",
                zhHans: "首次提示时允许「自动化」权限，以同步播放进度。"
            )
        }
        public static var permissionConnected: String { text(en: "Connected", zhHans: "已连接") }
        public static var permissionCheckButton: String { text(en: "Test Connection", zhHans: "检测连接") }
        public static var stepHoverTitle: String { text(en: "Hover + Hold ⌥ to Move & Tune", zhHans: "指向歌词并按住 ⌥ 即可拖动与调轴") }
        public static var stepHoverDesc: String {
            text(
                en: "Lyrics stay click-through by default and gently fade under your cursor.",
                zhHans: "默认完全鼠标穿透、鼠标靠近自动淡化避让，绝不挡操作。"
            )
        }
        public static var stepHotkeyTitle: String { text(en: "Global Boss-Key: ⌃⌥L", zhHans: "全局快捷开关：⌃⌥L") }
        public static var stepHotkeyDesc: String {
            text(
                en: "Toggle floating lyrics anytime from any app.",
                zhHans: "在任意应用中随时一键显示或隐藏悬浮歌词。"
            )
        }
        public static var getStartedButton: String { text(en: "Get Started", zhHans: "开始使用") }
        public static var openGuide: String { text(en: "Welcome Guide", zhHans: "使用引导") }
    }
}
