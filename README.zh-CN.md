<div align="center">

<img src="assets/icon.png" width="112" height="112" alt="Lyrift 应用图标" />

# Lyrift

**轻量、原生的 macOS Spotify 桌面悬浮歌词工具。**

免 API Key · 免 `sp_dc` Cookie · 不依赖私有 `MediaRemote` · 约 1.3 MB 安装包 · 纯 Swift 6

[![macOS](https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat&logo=apple&logoColor=white)](https://github.com/JoyceMkm/Lyrift/releases)
[![Arch](https://img.shields.io/badge/架构-arm64%20%7C%20x86__64%20%7C%20universal-18181B?style=flat)](#从源码构建)
[![Swift](https://img.shields.io/badge/Swift-6.0%20Strict%20Concurrency-F05138?style=flat&logo=swift&logoColor=white)](#从源码构建)
[![Dependencies](https://img.shields.io/badge/第三方依赖-0-22C55E?style=flat)](#架构概览)
[![License](https://img.shields.io/badge/License-MIT-3B82F6?style=flat)](LICENSE)

[English](README.md) · **简体中文**

</div>

---

## 简介

**Lyrift** 是一款使用纯 **Swift 6、SwiftUI 与 AppKit（`NSPanel`）** 开发的极简 macOS 菜单栏工具，专为 **Spotify macOS 桌面客户端** 提供实时同步的桌面悬浮歌词。

项目零外部依赖、安装包仅约 1.3 MB，通过 CoreServices 原生 Apple Events 与三源并行公共同步词库（`LRCLIB` + 网易云音乐 + 酷狗音乐）及内置手动搜词选择器协作，不依赖易失效的网页 Cookie 抓包，也不触碰 macOS 15.4+ 已封锁的私有 `MediaRemote` 接口，开箱即用。

---

## 核心优势

- **不受 macOS 15.4+ `MediaRemote` 封锁影响** — 完全不触碰私有 `MediaRemote.framework`。直接监听 `DistributedNotificationCenter`（`com.spotify.client.PlaybackStateChanged`）即时响应切歌与播控，结合线程安全的原生 Apple Events（`AESendMessage` 直连运行中 Spotify 的 PID、1.5 秒超时、1/3/7 属性两级轮询）与**前台感知自适应轮询**（Spotify 在前台时 `1.5s` / 后台播放时 `8s`，采用 `ContinuousClock` 定时合并休眠）校准进度——无后台 `NSAppleScript`、无 `osascript` 子进程、绝不误启动未打开的 Spotify，并自动过滤播客与广告（`spotify:episode:` / `spotify:ad:`）。
- **无需登录账号、API Key 或 `sp_dc` Cookie** — 不受 Spotify 内部 TOTP / `color-lyrics` 接口变动影响。并行查询 **LRCLIB**、**网易云音乐** 与 **酷狗音乐** 三大词库（按偏好排序，支持双语 `tlyric` 翻译），内置跨语种罗马音转写（如 `Mao Buyi` ↔ `毛不易`、`Hikaru Utada` ↔ `宇多田ヒカル`）、歌曲/歌手别名与副标题剥离匹配、严格的歌手+时长防错配校验，以及菜单栏内嵌**手动搜索与候选歌词选择器**。
- **极低能耗与原生 `NSPanel` 悬浮层（约 1.3 MB DMG）** — 无边框、不抢焦点、默认鼠标穿透，支持跨桌面（Spaces）与全屏应用上方置顶。采用**事件驱动的下一行精准定时器**（告别 80ms 高频轮询；隐藏、暂停或播完最后一行时彻底休眠）、**菜单栏弹窗隐藏零 CPU 动画门控**（关闭弹窗即完全停用动态均衡器、进度微条与旋转指示器）、免动态模糊的 CoreAnimation 缓存外阴影、**设置窗口关闭即释放内存**，并内置完整的 **英文与简体中文** 双语界面本地化。
- **克制顺手的 `⌥ Option` 交互** — 仅在歌词条可见且按住纯 **`⌥ Option`**（不含 `⌘`/`⌃`/`⇧`）并将指针移近/悬停于歌词条时才进入临时解锁交互（或在菜单栏手动解锁），可直接拖动歌词、微调单曲时间轴（`±0.5s`）、缩放字号（`A-`/`A+`）或播控；日常打字/快捷键绝不误弹窗，Spotify 未运行时保持静默。
- **离线缓存与断网自动恢复** — 明确区分网络异常与「暂无歌词」，提供一键重试并在网络恢复时自动重拉（`NWPathMonitor`）；内置 64 首内存 LRU + 500 首 SHA-256 磁盘 LRU 缓存（同步词 30 天 / 纯文本词 24 小时 / 无词负缓存 10 分钟），单曲时间偏移独立持久化。
- **可信 GitHub Releases 自动更新** — 锁定官方仓库 `JoyceMkm/Lyrift`，强制 HTTPS 可信域名白名单与重定向校验、按 CPU 架构匹配 `.dmg`、Fail-Closed 精确 `.sha256` 校验与可选 CryptoKit **Ed25519** `.dmg.sig` 验签、严格 `codesign --verify --deep --strict` + Bundle ID 检查，以及支持回滚的原子化 `.app` 覆盖升级。

---

## 技术路线对比

| 特性 | **Lyrift** | `sp_dc` Cookie 抓取类工具 | `MediaRemote` 通用监控工具 | Electron / 网页套壳悬浮窗 |
| :--- | :---: | :---: | :---: | :---: |
| 兼容 macOS 15.4+ 且无私有 API 绕过 | 支持 | 视实现而定 | 需系统二进制跳板 | 视实现而定 |
| 免登录、免 API Key、免 Cookie | 支持 | 需提取 `sp_dc` + 适配 TOTP | 支持 | 常需 OAuth |
| 原生 Apple Events（无 `osascript` / 无 `MediaRemote`） | 支持 | 不适用 | 否 | 视实现而定 |
| 事件驱动精准定时与前台自适应合并轮询 | 支持 | 视实现而定 | 视实现而定 | 较少 |
| 原生 `NSPanel` 全屏置顶与点击穿透 | 支持 | 视实现而定 | 视实现而定 | 易抢焦点 / 穿透受限 |
| 欧美 + 华语/日韩三源同步词库与手动选词 | `LRCLIB` + 网易云 + 酷狗并行 | 仅 Spotify 官方源 | 视实现而定 | 视实现而定 |
| 安装包体积 | **约 1.3 MB** | 5–30 MB | 5–20 MB | 80–200+ MB |
| 外部运行依赖 | **0** | 多项 | Perl 跳板 / CLI | Chromium + Node |

---

## 主要功能

- **外观、双语本地化与排版**
  - **完整双语界面**：跟随 macOS 系统语言自动切换 **英文（`en`）** 与 **简体中文（`zh-Hans`）**，覆盖悬浮窗、菜单栏、设置面板及系统权限文案。
  - **光学毛玻璃悬浮窗**：支持毛玻璃胶囊（`NSVisualEffectView`，搭配几何缓存的 CoreAnimation 外阴影，零动态模糊离屏开销）与无背景透明模式，搭配景深切行动画，提供双行（当前行 + 下一行/翻译）与单行极简显示模式。
  - **字体与缩放**：5 种字体（圆体 / 系统默认 / 苹方 / 衬线 / 等宽）、4 档字重、**14–60 pt** 平滑缩放；水平中轴 + 底部锚定，调字号不偏移。
  - **色彩与可读性**：主/副歌词均支持自定义取色器与快捷色板；三档文字轮廓（**无** / **轻阴影** / **细描边**）。
  - **控制中心菜单栏与原生设置面板**：控制中心风格菜单栏弹出面板（动态均衡器、实时进度微条与内嵌**手动搜词候选选择器**），具备**弹窗隐藏零 CPU 动画门控**（关闭弹窗后自动停止所有 `TimelineView` 与旋转加载动画）；搭配三标签页原生 `NSToolbar` 设置窗口（**外观 / 悬浮窗 / 通用**），提供 **4 种壁纸实时舞台预览**、**5 套风格预设与恢复默认**、**登录时启动（`SMAppService`）**、防抖持久化保存，以及**设置窗口关闭内存自动回收**（关闭即卸载 `NSWindow` 与 `NSHostingController`，重新打开时还原上次位置）。
- **Spotify IPC 与低能耗同步**
  - **原生 Apple Events 与前台自适应轮询**：在独立后台队列通过 `AESendMessage` 直连 Spotify 活跃进程 PID（1.5 秒超时），零主线程卡顿、零外部 `osascript` 进程；采用两级属性轮询（停止时仅查 1 项状态，同曲查 3 项，切歌查 7 项）与**前台感知自适应频率**（Spotify 位于前台时 `1.5s`、后台播放时 `8s`、暂停/停止 `10s`、未运行 `15s`、权限被拒 `30s`），配合 `ContinuousClock` 容差合并休眠（`150ms`–`2000ms`）显著降低后台唤醒能耗。
  - **播客与广告过滤**：自动识别 `spotify:episode:` 与 `spotify:ad:` 并跳过歌词检索。
  - **事件驱动换行调度**：通过二分查找计算精确的 `nextTransitionTime`，仅在下一句到达时唤醒渲染，彻底消除 80ms 定时轮询；隐藏或暂停时完全停表。
- **歌词管线与弹性缓存**
  - **三源并行查询**：使用 `withTaskGroup` 并发查询 **LRCLIB**、**网易云音乐** 与 **酷狗音乐**，按用户偏好顺序（自动 / 网易云优先 / 酷狗优先 / 仅 LRCLIB）优先选取 `同步歌词 > 纯音乐 > 纯文本歌词`。
  - **跨语种精准匹配与防错配**：支持中文繁简归一、按文字边界切分的跨语种罗马音转写（`Mao Buyi` ↔ `毛不易`、`Hikaru Utada` ↔ `宇多田ヒカル`）、歌曲/歌手别名（`alias` / `tns`）评分、副标题剥离多变体回退查询、CJK/无空格二元组 Dice 相似度，以及严格的歌手+时长校验（跨语种允许 `≤ 5.5s` 严苛时长误差以兼顾不同母带版本，坚决拦截同名错歌）。
  - **手动搜索与候选歌词选择器**：可在菜单栏弹窗中随时展开（无歌词或获取失败时亦可一键直达），跨全部已启用词库搜索候选，直观展示时长、来源词库与同步/纯文本标识，点击即可应用并以用户手选标记持久化缓存（30 天 TTL，切换词库偏好仍优先保留）。
  - **完整 LRC 解析**：支持 `[mm:ss.xx]`–`[mm:ss.xxxx]`、多时间戳展开、增强 LRC 行内标签清理、`[offset:ms]`、开场制作人员信息过滤、同时间戳双语合并及偏移对齐的 `tlyric` 翻译合并。
  - **失败重试与断网自愈**：网络或接口异常绝不误缓存为「无歌词」，界面提供清晰重试入口，并在网络恢复时经 `NWPathMonitor` 自动重拉。
  - **有界离线缓存**：64 首内存 LRU + 500 首 SHA-256 键值磁盘 LRU（`~/Library/Caches/Lyrift/lyrics`），支持分层 TTL（同步/纯音乐 **30 天**、纯文本 **24 小时**、内存无词负缓存 **10 分钟**）；单曲偏移独立存储于 `~/Library/Application Support/Lyrift/offsets.json`。
- **可信自动更新**
  - 仅从官方仓库 **`JoyceMkm/Lyrift`** 检查 GitHub Releases（已移除自定义仓库覆盖以保障供应链安全），支持启动后及每 24 小时自动检查，并在菜单栏清晰展示失败与重试状态。
  - 强制校验 HTTPS 可信域名白名单（含重定向）、按本机 CPU 架构选择 `.dmg`（`arm64` / `x86_64` / `universal`）、Fail-Closed 精确 `.sha256` 校验、可选 CryptoKit **Ed25519** `.dmg.sig` 验签、App Translocation 与可写权限预检、`CFBundleIdentifier` + `codesign --verify --deep --strict` 校验，以及支持回滚的原子替换重启。

---

## 快捷键

| 操作 | 快捷键 |
| :--- | :--- |
| 打开设置 | `⌘ ,` |
| 切换设置标签页（外观 / 悬浮窗 / 通用） | `⌘ 1` / `⌘ 2` / `⌘ 3` |
| 放大 / 缩小 / 重置字号 | `⌘ +` / `⌘ -` / `⌘ 0` |
| 临时拖动、缩放与调轴 | 歌词可见时按住纯 `⌥ Option` 并将指针移近歌词条 |
| 解锁状态下打开设置 | 双击歌词条 |
| 关闭设置窗口 | `⌘ W` |

---

## 架构概览

```mermaid
flowchart LR
    Spotify["Spotify 桌面客户端"] -->|"DistributedNotificationCenter<br/>PlaybackStateChanged"| Monitor["SpotifyPlaybackMonitor<br/>(前台 1.5s/后台 8s 合并轮询 · 锁安全)"]
    Spotify <-->|"原生 Apple Events (AESendMessage)<br/>直连 PID · 1.5s 超时 · 1/3/7 属性轮询"| Bridge["AppleScriptSpotifyBridge"]
    Bridge <--> Monitor
    Monitor --> Model["AppModel (@MainActor)<br/>NWPathMonitor · 事件驱动定时 · 手动选词"]
    Model --> Lyrics["LyricsService<br/>(三源并行 · 跨语种匹配 · 候选搜索)"]
    Lyrics --> Cache["LyricsCache<br/>(64 内存 LRU · 500 SHA-256 磁盘 LRU · TTL)"]
    Lyrics --> LRCLIB["LRCLIB API"]
    Lyrics --> NetEase["网易云音乐"]
    Lyrics --> Kugou["酷狗音乐"]
    Model --> Sync["LyricsSyncEngine<br/>(二分查找 · nextTransitionTime)"]
    Sync --> Panel["FloatingLyricsPanel<br/>(鼠标穿透 NSPanel · 智能 ⌥ · 中英双语)"]
    Model --> Updater["UpdateService & UpdateInstaller<br/>(可信 HTTPS · SHA-256/Ed25519 · codesign)"]
```

---

## 安装与使用

### 直接下载安装包（推荐）

1. 前往 [GitHub Releases](https://github.com/JoyceMkm/Lyrift/releases/latest) 下载 **`Lyrift-<version>-arm64.dmg`**。
2. 打开 `.dmg`，将 **`Lyrift.app`** 拖入 **`Applications`** 文件夹。
3. 若当前发布包使用本地 ad-hoc 签名（未经 Apple Developer ID 公证），首次打开如遇 macOS Gatekeeper 提示「无法验证开发者」，执行一次放行命令即可：
   ```bash
   xattr -cr /Applications/Lyrift.app
   ```
   （或在访达中右键 `Lyrift.app` 选择「打开」。）
4. 首次运行时在系统弹窗中允许「自动化」权限以与 Spotify 通信。

> **关于 ad-hoc 签名与 macOS「自动化（TCC）」权限的说明**：默认 ad-hoc 签名（`CODESIGN_IDENTITY="-"`）会将签名标识绑定到每次构建的 `CDHash`，每次更新后 `CDHash` 都会变化，因此 macOS 可能会要求重新授权 Spotify 自动化权限。如果你希望跨版本更新保留 TCC 权限，构建时通过 `CODESIGN_IDENTITY` 指定一个固定的本地自签名代码签名证书或 Apple `Developer ID Application` 证书即可（见下文）。

### 从源码构建

需要 **macOS 14.0+** 与 **Swift 6.0+ / Xcode**。支持 **`arm64`**（默认）、**`x86_64`** 与 **`universal`** 架构构建。

```bash
git clone https://github.com/JoyceMkm/Lyrift.git
cd Lyrift

# 运行全部单元测试（LRC 解析、同步引擎、词库与缓存、Spotify 监控、更新器、AppModel）
swift test

# 编译并签名校验 dist/Lyrift.app
# 用法：./scripts/build-app.sh [debug|release] [version] [arm64|x86_64|universal]
./scripts/build-app.sh release

# 打包发布用 dist/Lyrift-<version>-<arch>.dmg、.sha256（及可选 .sig）
# 用法：./scripts/build-release.sh [version] [arm64|x86_64|universal]
./scripts/build-release.sh
```

### 代码签名与 Ed25519 发布验签

- **固定证书签名（`CODESIGN_IDENTITY`）**：
  `scripts/build-app.sh` 与 `scripts/build-release.sh` 默认使用 ad-hoc 签名（`CODESIGN_IDENTITY="-"`）。若要跨更新保留 macOS TCC 自动化权限，或开启 Hardened Runtime（`--options runtime --timestamp`）用于公开发布，可将其设为钥匙串中的本地持久签名证书或 Apple **`Developer ID Application: ...`** 证书：
  ```bash
  CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
    ./scripts/build-release.sh 0.3.0 arm64
  ```
  两个脚本在完成前都会执行严格的 `codesign --verify --deep --strict` 校验。
- **Ed25519 发布签名（`LYRIFT_ED25519_PRIVATE_KEY_FILE`）**：
  如需为 DMG 生成配套 `.dmg.sig`（使用 CryptoKit Ed25519 对 DMG 原始 32 字节 SHA-256 摘要签名），传入 32 字节原始密钥文件、Base64 编码的 32 字节种子文件或 RFC 8410 PKCS#8 PEM 文件路径即可：
  ```bash
  LYRIFT_ED25519_PRIVATE_KEY_FILE="/path/to/lyrift-ed25519.pem" \
    ./scripts/build-release.sh 0.3.0 arm64
  ```
  （在 CI 环境中也可直接通过 `LYRIFT_ED25519_PRIVATE_KEY` 环境变量/Secret 传入。）

### GitHub Actions CI 与自动发布工作流

- **持续集成（`.github/workflows/ci.yml`）**：每次推送到 `main` 或发起 Pull Request 时，在 `macos-15` 运行 `swift build` 与 `swift test`。
- **自动发布（`.github/workflows/release.yml`）**：推送 `v*` 标签（如 `v0.3.0`）时触发，自动运行 `swift test`，使用可选仓库密钥 `CODESIGN_IDENTITY` 与 `LYRIFT_ED25519_PRIVATE_KEY` 调用 `./scripts/build-release.sh "$VERSION" arm64`，并将 `.dmg`、`.dmg.sha256` 及可选 `.dmg.sig` 发布至 GitHub Releases（包含 `-` 的标签自动标记为预发布版）。

---

## 隐私与权限说明

- **零统计、零埋点**，不收集任何个人数据或账号凭据。
- **仅申请 Spotify 自动化权限**：仅通过原生 Apple Events 读取播放进度、校准进度条拖动及响应可选播控按钮；仅在 Spotify 进程已运行时通信，绝不会擅自拉起 Spotify。
- **网络访问范围**：获取或搜索歌词时仅通过无本地磁盘缓存的临时会话请求 `lrclib.net`、`music.163.com` 与 `lyrics.kugou.com`；检查或下载更新时仅连接官方仓库 `JoyceMkm/Lyrift` 对应的可信 GitHub 域名（`api.github.com`、`github.com`、`objects.githubusercontent.com`、`release-assets.githubusercontent.com`，可在设置中关闭自动检查）。

---

## 系统要求与当前边界

- **系统版本**：macOS 14.0+（Sonoma、Sequoia 及更新版本）。
- **架构支持**：GitHub Releases 默认提供 Apple Silicon（`arm64`）安装包；源码构建支持 `arm64`、`x86_64` 与 `universal`。
- **播放器**：需使用 **Spotify macOS 桌面客户端**（暂不支持浏览器网页版）。
- **Bundle ID**：`com.lyrift.app`。

---

## 项目结构

```text
├── .github/workflows/
│   ├── ci.yml                # macOS 构建与测试 CI 工作流（push main / PR）
│   └── release.yml           # v* 标签自动测试、打包 DMG/SHA256/Ed25519 并发布 Release
├── assets/                   # README 图标资源
├── Resources/
│   ├── AppIcon.icns          # 编译后的 macOS 应用图标
│   ├── Info.plist            # 应用包元数据与支持的本地化语言（en, zh-Hans）
│   ├── en.lproj/             # 英文 InfoPlist 文案（自动化权限说明）
│   └── zh-Hans.lproj/        # 简体中文 InfoPlist 文案
├── Sources/
│   ├── LyriftCore/           # 可独立测试的核心库（零 UI 依赖）
│   │   ├── Cache/            # 64 内存 LRU + 500 SHA-256 磁盘 LRU、TTL 与单曲偏移
│   │   ├── Localization/     # 中英双语本地化模块（L10n）
│   │   ├── Models/           # Track（播客/广告过滤、SHA-256 键）、播放状态与设置模型
│   │   ├── Parsing/          # 增强 LRC 解析器、制作信息过滤与偏移对齐 tlyric 合并
│   │   ├── Providers/        # LRCLIB + 网易云 + 酷狗三源并行、跨语种匹配器与候选搜索
│   │   ├── Spotify/          # DistributedNotificationCenter、前台 1.5s/后台 8s 自适应轮询与 AESendMessage 桥接
│   │   ├── Sync/             # 二分查找解析器与事件驱动 nextTransitionTime
│   │   └── Update/           # 可信 HTTPS 更新检查、SHA-256/Ed25519 验签与原子替换
│   └── LyriftApp/            # 菜单栏应用（手动选词、隐藏零 CPU 门控）、NSPanel 悬浮层与可回收内存设置面板
├── Tests/
│   ├── LyriftCoreTests/      # 核心层单元测试（解析、同步、匹配、缓存、Spotify、更新器）
│   └── LyriftAppTests/       # AppModel 状态机、定时器、Option 交互门控与本地化测试
└── scripts/
    ├── build-app.sh          # 编译、同步版本号并签名校验 dist/Lyrift.app
    └── build-release.sh      # 打包 dist/Lyrift-<version>-<arch>.dmg、.sha256 与可选 .sig
```

## License

基于 [MIT License](LICENSE) 开源。
