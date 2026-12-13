<div align="center">

<img src="assets/icon.png" width="112" height="112" alt="Lyrift 应用图标" />

# Lyrift

**轻量、原生的 macOS Spotify 桌面悬浮歌词工具。**

免 API Key · 免 `sp_dc` Cookie · 不依赖私有 `MediaRemote` · 约 1.3 MB 安装包 · 纯 Swift 6

[![macOS](https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat&logo=apple&logoColor=white)](https://github.com/JoyceMkm/Lyrift/releases)
[![Arch](https://img.shields.io/badge/架构-Apple%20Silicon%20(arm64)-18181B?style=flat)](https://github.com/JoyceMkm/Lyrift/releases)
[![Swift](https://img.shields.io/badge/Swift-6.0-F05138?style=flat&logo=swift&logoColor=white)](#从源码构建)
[![Dependencies](https://img.shields.io/badge/第三方依赖-0-22C55E?style=flat)](#架构概览)
[![License](https://img.shields.io/badge/License-MIT-3B82F6?style=flat)](LICENSE)

[English](README.md) · **简体中文**

</div>

---

## 简介

**Lyrift** 是一款使用纯 **Swift 6、SwiftUI 与 AppKit（`NSPanel`）** 开发的极简 macOS 菜单栏工具，专为 **Spotify macOS 桌面客户端** 提供实时同步的桌面悬浮歌词。

项目零外部依赖、安装包仅约 1.3 MB，不依赖易失效的网页 Cookie 抓包，也不触碰 macOS 15.4+ 已封锁的私有 `MediaRemote` 接口，开箱即用。

---

## 核心优势

- **不受 macOS 15.4+ `MediaRemote` 封锁影响** — 直接监听 `DistributedNotificationCenter`（`com.spotify.client.PlaybackStateChanged`）即时响应切歌与播控，配合轻量预编译 `NSAppleScript` 校准进度条拖动（seek）与 Crossfade 漂移；运行前会先检测进程，绝不误启动未打开的 Spotify。
- **无需登录账号、API Key 或 `sp_dc` Cookie** — 不受 Spotify 内部 TOTP / `color-lyrics` 接口变动影响。内置 **LRCLIB** 主词库与 **网易云音乐** 自动回退，完整支持中英/中日双语翻译（`tlyric`）。
- **真正原生的 `NSPanel` 悬浮层** — 无边框、不抢焦点、默认鼠标穿透，支持跨桌面（Spaces）与全屏应用上方置顶；采用水平中轴 + 底部锚定，切字体、改粗细或缩放字号时原地居中不偏移。
- **顺手交互** — 按住 **`⌥ Option`**（或在菜单栏解锁）即可直接点在歌词文字任意位置拖动、微调时间轴（`±0.5s`，按单曲记忆）、一键缩放字号（`A-`/`A+`）或切歌；双击歌词条即可打开设置（`⌘,`）。
- **长驻内存克制** — Swift 6 严格并发、`NSAppleScript` 显式 `autoreleasepool` 隔离、内存歌词 64 首 LRU 封顶（磁盘缓存保留全部）、暂停时自动停掉渲染定时器。
- **内置 GitHub Releases 自动更新** — 支持启动静默检查或手动检查更新，下载 `arm64` `.dmg`、自动校验 `SHA256` 与 Bundle ID，退出后原子替换本地 `.app`（失败自动回滚）并重启新版。

---

## 技术路线对比

| 特性 | **Lyrift** | `sp_dc` Cookie 抓取类工具 | `MediaRemote` 通用监控工具 | Electron / 网页套壳悬浮窗 |
| :--- | :---: | :---: | :---: | :---: |
| 兼容 macOS 15.4+ 且无私有 API 绕过 | 支持 | 视实现而定 | 需系统二进制跳板 | 视实现而定 |
| 免登录、免 API Key、免 Cookie | 支持 | 需提取 `sp_dc` + 适配 TOTP | 支持 | 常需 OAuth |
| 原生 `NSPanel` 全屏置顶与点击穿透 | 支持 | 视实现而定 | 视实现而定 | 易抢焦点 / 穿透受限 |
| 欧美 + 华语/日韩双语同步词库 | `LRCLIB` + 网易云 | 仅 Spotify 官方源 | 视实现而定 | 视实现而定 |
| 安装包体积 | **约 1.3 MB** | 5–30 MB | 5–20 MB | 80–200+ MB |
| 外部运行依赖 | **0** | 多项 | Perl 跳板 / CLI | Chromium + Node |

---

## 主要功能

- **外观与排版**
  - **显示模式**：双行（当前行 + 下一行/翻译）与单行极简。
  - **字体与缩放**：5 种字体（圆体 / 系统默认 / 苹方 / 衬线 / 等宽）、4 档字重、**14–60 pt** 平滑缩放。
  - **色彩与可读性**：主/副歌词均支持自定义取色器与快捷色板；毛玻璃 / 无背景两档背景；三档文字轮廓（**无** / **轻阴影** / **细描边**），浅色与深色桌面均清晰通透。
  - **设置窗口**：简洁的 **外观 / 通用** 双分页面板，内置实时同步预览。
- **歌词解析与同步**
  - 完整 LRC 解析：支持标准/毫秒时间戳、多时间戳展开、增强 LRC 行内标签清理、`[offset:ms]`、同时间戳双语合并及 `tlyric` 容差对齐。
  - 本地离线缓存（`~/Library/Caches/Lyrift/lyrics`），单曲时间偏移独立持久化（`~/Library/Application Support/Lyrift/offsets.json`），清缓存不丢调轴记录。

---

## 快捷键

| 操作 | 快捷键 |
| :--- | :--- |
| 打开设置 | `⌘ ,` |
| 放大 / 缩小 / 重置字号 | `⌘ +` / `⌘ -` / `⌘ 0` |
| 临时拖动、缩放与调轴 | 按住 `⌥ Option` |
| 解锁状态下打开设置 | 双击歌词条 |
| 关闭设置窗口 | `⌘ W` |

---

## 架构概览

```mermaid
flowchart LR
    Spotify["Spotify 桌面客户端"] -->|"DistributedNotificationCenter<br/>PlaybackStateChanged"| Monitor["SpotifyPlaybackMonitor"]
    Spotify <-->|"低频预编译 NSAppleScript<br/>(进度校准与播控)"| Bridge["AppleScriptSpotifyBridge"]
    Bridge <--> Monitor
    Monitor --> Model["AppModel (@MainActor)"]
    Model --> Lyrics["LyricsService"]
    Lyrics --> Cache["LyricsCache<br/>(64 首内存 LRU + 磁盘缓存)"]
    Lyrics --> LRCLIB["LRCLIB"]
    Lyrics --> NetEase["网易云音乐"]
    Model --> Sync["LyricsSyncEngine<br/>(二分查找 + 单曲偏移)"]
    Sync --> Panel["FloatingLyricsPanel<br/>(鼠标穿透 NSPanel + SwiftUI)"]
    Model --> Updater["UpdateService & UpdateInstaller<br/>(GitHub Releases + SHA256 覆盖升级)"]
```

---

## 安装与使用

### 直接下载安装包（推荐）

1. 前往 [GitHub Releases](https://github.com/JoyceMkm/Lyrift/releases/latest) 下载 **`Lyrift-0.1.0-arm64.dmg`**。
2. 打开 `.dmg`，将 **`Lyrift.app`** 拖入 **`Applications`** 文件夹。
3. 当前版本使用本地 ad-hoc 签名（暂未做付费 Apple Developer ID 公证），首次打开若遇到 macOS 提示「无法验证开发者」，执行一次放行命令即可：
   ```bash
   xattr -cr /Applications/Lyrift.app
   ```
   （或在访达中右键 `Lyrift.app` 选择「打开」。）
4. 首次运行时在系统弹窗中允许「自动化」权限以读取 Spotify 进度。

### 从源码构建

需要 **macOS 14.0+**、**Apple Silicon (`arm64`)** 与 **Swift 6.0+ / Xcode**。

```bash
git clone https://github.com/JoyceMkm/Lyrift.git
cd Lyrift

# 运行单元测试
swift test

# 编译并签名 dist/Lyrift.app
./scripts/build-app.sh release

# 打包发布用 dist/Lyrift-0.1.0-arm64.dmg 与 .sha256
./scripts/build-release.sh
```

---

## 隐私与权限说明

- **零统计、零埋点**，不收集任何个人数据或账号凭据。
- **仅申请 Spotify 自动化权限**：用于读取播放进度、校准进度条拖动和响应菜单栏播控按钮。
- **网络访问范围**：仅在获取歌词时请求 `lrclib.net` / `music.163.com`，在检查更新时请求 `api.github.com`（可在设置中关闭自动检查）。

---

## 系统要求与当前边界

- **系统与架构**：macOS 14.0+，Apple Silicon（`arm64`）。
- **播放器**：需使用 **Spotify macOS 桌面客户端**（暂不支持浏览器网页版）。

## License

基于 [MIT License](LICENSE) 开源。
