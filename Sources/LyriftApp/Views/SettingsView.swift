import AppKit
import LyriftCore
import SwiftUI

private enum SettingsTab: String, CaseIterable, Identifiable {
    case appearance
    case general

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appearance: return "外观"
        case .general: return "通用"
        }
    }

    var icon: String {
        switch self {
        case .appearance: return "textformat"
        case .general: return "slider.horizontal.3"
        }
    }
}

struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var selectedTab: SettingsTab = .appearance

    private var primaryColorBinding: Binding<Color> {
        Binding(
            get: { Color(rgba: model.settings.primaryColor) },
            set: { newValue in
                model.settings.primaryColor = newValue.toRGBAColor(fallback: model.settings.primaryColor)
            }
        )
    }

    private var secondaryColorBinding: Binding<Color> {
        Binding(
            get: { Color(rgba: model.settings.secondaryColor) },
            set: { newValue in
                model.settings.secondaryColor = newValue.toRGBAColor(fallback: model.settings.secondaryColor)
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider()

            Group {
                switch selectedTab {
                case .appearance:
                    appearanceTab
                case .general:
                    generalTab
                }
            }
        }
        .frame(width: 460, height: 530)
        .task {
            await model.refreshCacheCount()
        }
    }

    private var tabBar: some View {
        HStack(spacing: 6) {
            ForEach(SettingsTab.allCases) { tab in
                let active = selectedTab == tab
                Button {
                    selectedTab = tab
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 12, weight: .medium))
                        Text(tab.title)
                            .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                    }
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(active ? Color.primary.opacity(0.09) : Color.clear)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 9)
    }

    private var appearanceTab: some View {
        Form {
            Section {
                previewBanner
            }

            Section("文字") {
                Picker("字体", selection: $model.settings.fontFamily) {
                    ForEach(LyricsFontFamily.allCases) { family in
                        Text(family.title).tag(family)
                    }
                }

                Picker("字重", selection: $model.settings.fontWeight) {
                    ForEach(LyricsFontWeight.allCases) { weight in
                        Text(weight.title).tag(weight)
                    }
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("大小")
                        Spacer()
                        HStack(spacing: 5) {
                            Button("A-") { model.decreaseFontSize() }
                                .controlSize(.mini)
                            Text("\(Int(model.settings.fontSize)) pt")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 40)
                            Button("A+") { model.increaseFontSize() }
                                .controlSize(.mini)
                        }
                    }
                    Slider(
                        value: $model.settings.fontSize,
                        in: AppSettings.minFontSize...AppSettings.maxFontSize,
                        step: 1
                    )
                }
            }

            Section("色彩与样式") {
                HStack {
                    Text("主歌词")
                    Spacer()
                    HStack(spacing: 8) {
                        ForEach(AccentColorPreset.allCases) { preset in
                            let selected = model.settings.primaryColor == preset.rgba
                            Button {
                                model.settings.primaryColor = preset.rgba
                            } label: {
                                Circle()
                                    .fill(Color(rgba: preset.rgba))
                                    .frame(width: 18, height: 18)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(
                                                selected ? Color.accentColor : Color.primary.opacity(0.22),
                                                lineWidth: selected ? 2.2 : 1
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(preset.title)
                        }

                        ColorPicker("", selection: primaryColorBinding, supportsOpacity: true)
                            .labelsHidden()
                    }
                }

                ColorPicker("副歌词 / 翻译", selection: secondaryColorBinding, supportsOpacity: true)

                Picker("行数", selection: $model.settings.displayMode) {
                    ForEach(LyricsDisplayMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Picker("背景", selection: $model.settings.backdropStyle) {
                    ForEach(BackdropStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)

                Picker("轮廓", selection: $model.settings.textEffect) {
                    ForEach(TextEffectStyle.allCases) { effect in
                        Text(effect.title).tag(effect)
                    }
                }
                .pickerStyle(.segmented)

                Toggle("显示翻译", isOn: $model.settings.showTranslation)

                if model.settings.backdropStyle == .frostedPill {
                    HStack(spacing: 12) {
                        Text("透明度")
                        Slider(value: $model.settings.backdropOpacity, in: 0.2...0.95, step: 0.05)
                        Text("\(Int(model.settings.backdropOpacity * 100))%")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, alignment: .trailing)
                    }
                }

                HStack(spacing: 12) {
                    Text("最大宽度")
                    Slider(value: $model.settings.maxOverlayWidth, in: 420...1400, step: 20)
                    Text("\(Int(model.settings.maxOverlayWidth))")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var generalTab: some View {
        Form {
            Section("窗口") {
                Toggle(isOn: $model.settings.isClickThroughLocked) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("鼠标穿透")
                        Text("按住 ⌥ 可随时拖动位置")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle("全屏时置顶", isOn: $model.settings.showOverFullscreen)
                Toggle("暂停时隐藏", isOn: $model.settings.hideWhenPaused)

                HStack {
                    Text("窗口位置")
                    Spacer()
                    Button("居中") { model.resetOverlayPosition() }
                        .controlSize(.small)
                }
            }

            Section("词库") {
                Picker("歌词源", selection: $model.settings.providerPreference) {
                    ForEach(ProviderPreference.allCases) { pref in
                        Text(pref.title).tag(pref)
                    }
                }

                HStack {
                    Text("本地缓存")
                    Spacer()
                    Text("已缓存 \(model.cachedTrackCount) 首")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("清空") { model.clearLyricsCache() }
                        .controlSize(.small)
                }
            }

            Section("更新") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("版本 v\(model.currentVersion.description)")
                        if let statusText = updateStatusSubtitle {
                            Text(statusText)
                                .font(.caption)
                                .foregroundStyle(isUpdateError ? Color.red : Color.secondary)
                        }
                    }
                    Spacer()
                    updateActionButton
                }

                if case let .installing(_, stage) = model.updateState {
                    VStack(alignment: .leading, spacing: 4) {
                        if case let .downloading(progress) = stage {
                            ProgressView(value: progress)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }

                if case let .available(release) = model.updateState {
                    HStack {
                        if !release.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(release.notes.trimmingCharacters(in: .whitespacesAndNewlines))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button("查看发布页") {
                            model.openReleasePage(release.htmlURL)
                        }
                        .controlSize(.small)
                        .buttonStyle(.link)
                    }
                }

                Toggle("启动时自动检查", isOn: $model.settings.autoCheckUpdates)

                HStack(spacing: 8) {
                    Text("仓库")
                    TextField("owner/repo", text: $model.settings.updateRepository)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .multilineTextAlignment(.trailing)
                }
            }

            Section("快捷键") {
                shortcutRow(title: "偏好设置", keys: ["⌘", ","])
                shortcutRow(title: "放大 / 缩小 / 重置字号", keys: ["⌘+", "⌘-", "⌘0"])
                shortcutRow(title: "临时拖动歌词", keys: ["按住 ⌥"])
            }
        }
        .formStyle(.grouped)
    }

    private var previewPrimaryLine: String {
        if let line = model.currentFrame.currentLine?.text,
           !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return line
        }
        return "晚风吹过窗台"
    }

    private var previewSecondaryLine: String {
        if model.settings.showTranslation,
           let translation = model.currentFrame.currentLine?.translation,
           !translation.isEmpty
        {
            return translation
        }
        if let next = model.currentFrame.nextLine?.text, !next.isEmpty {
            return next
        }
        return "When the night has come"
    }

    private var previewBanner: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.13, green: 0.15, blue: 0.21),
                    Color(red: 0.19, green: 0.16, blue: 0.24)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            VStack(spacing: 3) {
                Text(previewPrimaryLine)
                    .font(.lyriftFont(
                        family: model.settings.fontFamily,
                        size: CGFloat(min(28, model.settings.fontSize)),
                        weight: model.settings.fontWeight
                    ))
                    .foregroundStyle(Color(rgba: model.settings.primaryColor))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .lyricsTextEffect(model.settings.textEffect, isSecondary: false)

                if model.settings.displayMode == .dualLine || model.settings.showTranslation {
                    Text(previewSecondaryLine)
                        .font(.lyriftFont(
                            family: model.settings.fontFamily,
                            size: CGFloat(min(17, max(12, model.settings.fontSize * 0.62))),
                            weight: .medium
                        ))
                        .foregroundStyle(Color(rgba: model.settings.secondaryColor))
                        .lineLimit(1)
                        .lyricsTextEffect(model.settings.textEffect, isSecondary: true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background {
                if model.settings.backdropStyle == .frostedPill {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.black.opacity(model.settings.backdropOpacity * 0.52))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                        )
                }
            }
            .padding(10)
        }
        .frame(height: 84)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
    }

    @ViewBuilder
    private var updateActionButton: some View {
        switch model.updateState {
        case .checking:
            ProgressView()
                .controlSize(.small)
        case .available(let release):
            Button("更新并重启") {
                model.installUpdate(release)
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
        case .installing:
            Text("更新中…")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .idle, .upToDate, .failed:
            Button("检查更新") {
                model.checkForUpdates(silent: false)
            }
            .controlSize(.small)
        }
    }

    private var isUpdateError: Bool {
        if case .failed = model.updateState { return true }
        return false
    }

    private var updateStatusSubtitle: String? {
        switch model.updateState {
        case .idle:
            return nil
        case .checking:
            return "正在检查…"
        case .upToDate(let latest):
            return "已是最新版本（\(latest)）"
        case .available(let release):
            return "有新版本 \(release.tagName)"
        case .installing(_, let stage):
            switch stage {
            case .downloading(let p): return "正在下载… \(Int((p * 100).rounded()))%"
            case .verifying: return "正在校验 SHA256…"
            case .mounting: return "正在打开安装包…"
            case .preparingSwap: return "正在准备覆盖…"
            case .readyToRelaunch: return "即将自动重启…"
            }
        case .failed(let message):
            return message
        }
    }

    private func shortcutRow(title: String, keys: [String]) -> some View {
        HStack {
            Text(title)
            Spacer()
            HStack(spacing: 4) {
                ForEach(keys, id: \.self) { key in
                    Text(key)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.primary.opacity(0.07))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
                        )
                }
            }
        }
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var window: NSWindow?

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    func show() {
        model.isSettingsWindowOpen = true

        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingController(rootView: SettingsView(model: model))
        let window = NSWindow(contentViewController: hosting)
        window.title = "Lyrift 设置"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        model.isSettingsWindowOpen = false
    }
}
