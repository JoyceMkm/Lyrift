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

**Lyrift** 是一款零外部依赖的原生 macOS 菜单栏应用，使用纯 **Swift 6、SwiftUI 与 AppKit（`NSPanel`）** 构建，为 **Spotify macOS 桌面客户端** 提供实时桌面悬浮歌词、可选菜单栏实时歌词与可点击跳转的全文歌词窗口。

项目摒弃 Electron 套壳、易失效的网页 Cookie 抓包以及 macOS 15.4+ 受限的私有 `MediaRemote` 框架，结合 CoreServices 原生 Apple Events（`AESendMessage`）、休眠安全单调时钟同步管线、多源并行逐字词库仲裁（**LRCLIB** + **网易云音乐** + **酷狗音乐** + **本地 `.lrc`**）以及 Fail-Closed SHA-256 + Ed25519 自动更新，在约 1.3 MB 体积内保持精准同步与极低能耗。

---

## 核心优势

- **不受 macOS 15.4+ `MediaRemote` 封锁影响** — 完全不触碰私有 `MediaRemote.framework`，无 `osascript` 子进程，也不在后台线程调用 `NSAppleScript`。`AppleEventSpotifyBridge` 在专用串行队列通过 `AESendMessage` 直连缓存的 Spotify 活跃进程 `pid_t`（`1.5s` 超时、同曲 3 属性快路径复用元数据、`pPos` `setd` 点击跳转进度、`AEDeterminePermissionToAutomateTarget` 静默探测自动化权限恢复），配合 `.deliverImmediately` 分布式通知、休眠安全的 `CLOCK_UPTIME_RAW` 插值，并自动过滤播客与广告（`spotify:episode:` / `spotify:ad:`）。
- **免账号登录、免 API Key、免 `sp_dc` Cookie** — 不受 Spotify 网页端 TOTP / `color-lyrics` 封锁影响。并发仲裁 **LRCLIB**、**网易云音乐**（`yrc` 逐字时间轴 + `tlyric` 翻译 + `romalrc` 注音/罗马音）与 **酷狗音乐**（`krc` XOR+zlib 逐字时间轴 + `[language]` 翻译/注音），支持 `5s` 软超时 / `15s` 硬超时与有界搜索预算、跨语种罗马音匹配（`Mao Buyi` ↔ `毛不易`、`Hikaru Utada` ↔ `宇多田ヒカル`）、**本地 `.lrc`** 自动发现/导入导出，以及菜单栏内嵌手动搜词选择器。
- **零高频轮询与近似 0% 待机 CPU** — 通过 `PlaybackPositionEstimator`（`0.1s` 视觉提前量、RTT 中点打点、`0.75×` 单调减速回拉防回跳、`0.025s` 漂移重锚）与事件驱动的一次性换行 `Timer` 精准对齐 `nextTransitionTime`，隐藏或暂停时彻底停表；配合菜单栏弹窗隐藏零 CPU 动画门控、几何缓存 CoreAnimation 外阴影以及设置窗口关闭内存自动回收。
- **克制顺手的悬浮窗、菜单栏歌词与全文阅读器** — 默认完全鼠标穿透，支持**鼠标靠近自动淡化避让（Smart Cursor Dodge）**（无需辅助功能权限）、**多显示器独立相对锚点**与 `±10pt` 居中磁吸、**6 套光学风格预设**（含适配浅色壁纸的**浅色磨砂**）、可选**菜单栏实时歌词**（适配 MacBook 刘海屏安全宽度）、支持点击跳转进度的**全文歌词窗口**，以及无需辅助功能权限的 **Carbon 全局快捷键**。
- **弹性缓存与永久手动选词** — 手动选择及导入的 `.lrc` 歌词永久保存在 `~/Library/Application Support/Lyrift/selections`（无 TTL，清空缓存后仍保留），搭配 64 首内存 LRU + 500 首 SHA-256 磁盘 LRU（90% 低水位批量淘汰）、`10 分钟`部分失败重查、独立单曲偏移、全局音频延迟补偿（`-5.0s…+5.0s`）与 `NWPathMonitor` 断网重连自动重拉。
- **可信 GitHub Releases 自动更新** — 仅通过无盘缓存的临时 HTTPS 会话连接官方仓库 `JoyceMkm/Lyrift`，强制可信域名白名单与重定向校验、按架构匹配 `.dmg`、Fail-Closed `.sha256` + CryptoKit **Ed25519** `.dmg.sig` 验签（校验构建时自动嵌入的 `LyriftUpdatePublicKey`）、`codesign --verify --deep --strict` 完整性检查与可回滚原子覆盖升级。

---

## 技术路线对比

| 特性 | **Lyrift** | `sp_dc` Cookie 抓取类工具 | `MediaRemote` 通用监控工具 | Electron / 网页套壳悬浮窗 |
| :--- | :---: | :---: | :---: | :---: |
| 兼容 macOS 15.4+ 且无私有 API 绕过 | 支持 | 视实现而定 | 需系统二进制跳板 | 视实现而定 |
| 免登录、免 API Key、免 Cookie | 支持 | 需提取 `sp_dc` + 适配 TOTP | 支持 | 常需 OAuth |
| 原生 Apple Events（`AESendMessage`，无 `osascript`） | 支持 | 不适用 | 否 | 视实现而定 |
| 休眠安全单调时钟、减速防回跳与一次性换行定时 | 支持 | 视实现而定 | 视实现而定 | 较少 |
| 原生 `NSPanel` 悬浮窗 + 菜单栏歌词 + 全文阅读器 | 支持 | 视实现而定 | 视实现而定 | 易抢焦点 / 穿透受限 |
| 零辅助功能权限的全局快捷键与鼠标避让 | 支持 | 较少 | 较少 | 较少 |
| 多源逐字词库（`LRCLIB` + 网易云 + 酷狗 + 本地 `.lrc`） | 支持 | 仅 Spotify 官方源 | 视实现而定 | 视实现而定 |
| 安装包体积 | **约 1.3 MB** | 5–30 MB | 5–20 MB | 80–200+ MB |
| 外部运行依赖 | **0** | 多项 | Perl 跳板 / CLI | Chromium + Node |

---

## 主要功能

### 播放同步与低能耗架构

- **原生 Apple Events 桥接（`AppleEventSpotifyBridge`）**：在专用串行后台队列通过 `AESendMessage` 直连缓存的 Spotify 活跃进程 `pid_t`（`1.5s` 超时，遇到 `-600`/`-609` 自动失效缓存并重试一次）。采用两级属性读取（停止时查 1 项，同曲 ID 通过 3 属性快路径复用曲目元数据，切歌时查 7 项），支持通过 `core`/`setd` 写入 `pPos` 实现点击歌词跳转进度，并通过 `AEDeterminePermissionToAutomateTarget` 静默探测自动化权限恢复——绝不弹出多余弹窗，也绝不误拉起未打开的 Spotify。
- **休眠安全时钟与平滑进度估计**：`PlaybackClock` 基于 Darwin `CLOCK_UPTIME_RAW`（系统休眠时自动暂停，不受 NTP 或手动改系统时间影响），并在 `NSWorkspace.didWakeNotification` 与 `screensDidWakeNotification` 唤醒时立即强制重同步。`PlaybackPositionEstimator` 融合 RTT 中点打点（慢于 `120ms` 的回复自动重读一次）、`0.1s` 视觉提前量、落后时即时前跳、领先时以 `0.75×` 单调减速收敛（杜绝微小漂移校正把上一句闪回屏幕）以及 `0.025s` 漂移重锚阈值（叠加最高 `0.1s` 的测量不确定度容差）。
- **即时通知与自适应合并轮询**：使用 `.deliverImmediately` 注册 `com.spotify.client.PlaybackStateChanged` 分布式通知（确保菜单栏应用处于非活跃状态时依然即时送达），切歌起步时执行 `200ms` + `700ms` 双重确认以规避 Spotify 初始 ~500ms 进度停滞。后台漂移检查采用 `ContinuousClock` 容差合并休眠：Spotify 位于前台或处于 6 秒切歌/聚焦/唤醒加速窗口内为 `1.5s`（`150ms` 容差），后台稳定播放为 `3s`（`300ms` 容差），暂停/停止 `10s`，未运行 `15s`，权限被拒 `30s`。
- **事件驱动精准换行（近似 0% 待机 CPU）**：`LyricsSyncEngine` 通过二分查找得出精确 `nextTransitionTime`，结合 `PlaybackPositionEstimator.timeUntil(...)` 调度一次性 `Timer`。仅当悬浮窗、菜单栏歌词或全文歌词窗口任一开启时运行，隐藏、暂停或播完最后一行时彻底停表；自动识别并跳过播客（`spotify:episode:`）与广告（`spotify:ad:`）。

### 多源逐字词库、注音与本地 `.lrc`

- **三源并发仲裁**：使用 `withTaskGroup` 并发请求 **LRCLIB**、**网易云音乐** 与 **酷狗音乐**，内置 `5s` 软超时 / `15s` 硬超时、结果已不可被未返回词库超越时提前结束、单词库自动搜索次数上限（`≤ 4` 次），并按偏好（自动 / 网易云优先 / 酷狗优先 / 仅 LRCLIB）优先选取 `同步歌词 > 纯音乐 > 纯文本歌词`。
- **逐字卡拉 OK、翻译与注音（罗马音）**：
  - **网易云音乐**：解析 `yrc` 逐字时间轴，并同步合并 `tlyric` 翻译与 `romalrc` 注音/罗马音轨道。
  - **酷狗音乐**：使用系统内置 `zlib` 解密解析 `krc1`（16 字节 XOR + 带大小上限保护的 zlib 解压）逐字时间轴及 `[language]` 翻译/注音轨道，自动回退普通 `lrc` 并兼容 UTF-8 / UTF-16 / GB18030 编码。
  - **增强 LRC 与标准 LRC**：支持 `<mm:ss.xx>` 行内逐字标签、1–6 位小数时间戳、多时间戳展开、`[offset:ms]`、HTML 实体解码、开场制作人员行过滤与偏移对齐双语合并。
- **跨语种精准匹配与防错配**：支持中文繁简归一、按文字边界切分的跨语种罗马音转写（`Mao Buyi` ↔ `毛不易`、`Hikaru Utada` ↔ `宇多田ヒカル`）、歌曲/歌手别名与副标题剥离变体匹配，以及严格的歌手+时长防错配校验（`3s` 同版本时长档位）。
- **本地 `.lrc` 自动发现与导入导出**：联网查询前自动扫描 `~/Library/Application Support/Lyrift/LocalLyrics/`（按 `{diskCacheKey}.lrc`、`{歌手} - {歌名}.lrc`、`{歌名}.lrc` 及清理后的标题/歌手名匹配）。支持在菜单栏弹窗或全文歌词窗口随时**导入 `.lrc`**（固定到当前曲目）或**导出标准 `.lrc`**。
- **手动选词与弹性缓存体系**：
  - 菜单栏弹窗内置手动搜索与候选选择器，可查看来源词库、专辑名、曲目时长与同步/纯文本标识。
  - **永久手动固定**：用户手动选择及导入的歌词存放在 `~/Library/Application Support/Lyrift/selections`，**无 TTL 过期**、清空缓存后仍保留、切换词库偏好不覆盖，仅在点击「重新匹配 / 恢复自动匹配」后解除。
  - **有界内存与磁盘缓存**：64 首内存 LRU + 500 首 SHA-256 磁盘 LRU（`~/Library/Caches/Lyrift/lyrics`），内存命中零磁盘系统调用、冷加载 mtime 更新 1 小时节流、超限时按 **90% 低水位批量淘汰**、自动清理损坏 `.json` 缓存；分层 TTL 为同步/纯音乐 **30 天**、纯文本 **24 小时**、内存无词负缓存 **10 分钟**，另有 **10 分钟**部分失败重查机制（期间先展示已有缓存，到期后后台重试此前超时/失败的词库）。
  - **时间偏移与断网自愈**：单曲偏移防抖保存于 `~/Library/Application Support/Lyrift/offsets.json`（损坏时先备份再重写）；网络异常绝不误写负缓存，断网恢复时由 `NWPathMonitor` 自动重拉。

### 桌面悬浮窗、菜单栏实时歌词、全文阅读器与设置

- **光学悬浮窗与 6 套预设**：无边框、不抢焦点的 `NSPanel`，支持全屏应用置顶与跨桌面（Spaces）常驻。内置 **6 套光学风格预设**——**通透毛玻璃**、**电影字幕**、**极简悬浮**、**黑胶暖金**、**冰雾蓝调** 与适配明亮壁纸的 **浅色磨砂（Light Frosted）**——支持恢复默认、5 种字体、4 档字重、**14–60 pt** 底部居中锚定缩放、主/副歌词 RGB 取色器、3 档文字边缘效果（无 / 轻阴影 / 细描边）、双行/单行模式、可选**逐字/逐行卡拉 OK 高亮**，以及独立开关**翻译**与**注音（罗马音）**。
- **鼠标靠近避让与多显示器相对锚点**：
  - **鼠标靠近自动淡化（Smart Cursor Dodge）**：锁定穿透状态下鼠标移近歌词条时自动淡化（透明度 `5%–60%` 可调），方便阅读或点击下方窗口，按住 `⌥` 立即恢复；无需辅助功能权限，隐藏或解锁时零监听开销。
  - **多显示器独立锚点与居中磁吸**：按显示器硬件标识（`CGDisplayVendorNumber`/`Model`/`Serial`）记录归一化相对位置，插拔外接显示器或切换合盖模式时自动还原各屏幕布局且绝不裁出屏幕边缘；拖动接近水平中线 `±10pt` 时自动磁吸对齐（按住 `⌘` 临时禁用磁吸）。
- **悬停按住 `⌥` 交互与音频延迟补偿**：将指针移至可见歌词并按住 **`⌥ Option`**，可直接拖动位置、以 **`±0.1s`** 步进微调单曲时间偏移（同时按住 **`⌥ + ⇧`** 为 **`±0.5s`** 粗调）、调整字号或控制播放。设置面板提供 **全局音频延迟补偿（`-5.0s…+5.0s`）**，统一校正蓝牙耳机 / AirPods 的音频播放延迟。
- **菜单栏实时歌词**：可选开启独立原生 `NSStatusItem`（`12.5pt medium` 系统自适应配色，关闭时彻底移除），支持自定义最大宽度（`120–360 pt`）、MacBook 刘海屏安全宽度裁剪（`auxiliaryTopRightArea`）与右键快捷菜单（显示/隐藏悬浮歌词、锁定/解锁穿透、打开全文歌词、偏好设置、退出）。
- **全文歌词窗口（`⌃⌥⇧L` 或菜单栏入口）**：独立可滚动窗口，完整浏览同步或纯文本歌词，支持**跟随当前播放**、**点击任意歌词行直接跳转 Spotify 进度**、复制单行 / 复制全文以及导入导出 `.lrc`。
- **控制中心面板、设置与首次引导**：完整中英双语（`en` / `zh-Hans`）本地化，具备弹窗关闭零 CPU 动画门控、三标签页原生 `NSToolbar` 设置窗口（**外观 / 悬浮窗 / 通用**，含 4 种壁纸实时舞台预览）、**开机自动启动（`SMAppService`）**、关闭设置即释放窗口内存，以及简洁的一次性**首次启动引导卡片**。

---

## 快捷键

### 全局快捷键（Carbon `RegisterEventHotKey` — 无需辅助功能 / 输入监控权限）

在任意应用中均可直接触发、待机零 CPU 占用，可在 **设置 → 通用** 中随时开关。

| 操作 | 快捷键 |
| :--- | :--- |
| 显示 / 隐藏悬浮歌词 | `⌃ ⌥ L` |
| 锁定 / 解锁鼠标穿透 | `⌃ ⌥ K` |
| 微调单曲时间偏移（`-0.1s` / `+0.1s` / 重置） | `⌃ ⌥ [` / `⌃ ⌥ ]` / `⌃ ⌥ 0` |
| 打开全文歌词窗口 | `⌃ ⌥ ⇧ L` |

### 应用、悬浮窗与窗口快捷键

| 操作 | 快捷键 |
| :--- | :--- |
| 临时拖动、缩放与微调偏移（`±0.1s`） | 悬停歌词条并按住 `⌥ Option` |
| 粗调单曲时间偏移（`±0.5s`） | 按住 `⌥ + ⇧` 点击偏移加减按钮 |
| 临时跳过 `±10pt` 水平居中磁吸 | 拖动悬浮窗时按住 `⌘` |
| 解锁状态下打开设置 | 双击歌词条 |
| 打开偏好设置 | `⌘ ,` |
| 切换设置标签页（外观 / 悬浮窗 / 通用） | `⌘ 1` / `⌘ 2` / `⌘ 3` |
| 放大 / 缩小 / 重置字号 | `⌘ +` / `⌘ -` / `⌘ 0` |
| 关闭当前 Lyrift 窗口 | `⌘ W` |
| 退出 Lyrift | `⌘ Q` |

---

## 架构概览

```mermaid
flowchart LR
    Spotify["Spotify 桌面客户端"] -->|"DistributedNotificationCenter<br/>.deliverImmediately PlaybackStateChanged"| Monitor["SpotifyPlaybackMonitor<br/>(CLOCK_UPTIME_RAW · 唤醒重同步 · 1.5s/3s 自适应轮询)"]
    Spotify <-->|"原生 Apple Events (AESendMessage)<br/>缓存 PID · 3 属性快路径 · pPos 跳转 · 静默 TCC 探测"| Bridge["AppleEventSpotifyBridge"]
    Bridge <--> Monitor
    Monitor --> Model["AppModel (@MainActor)<br/>PlaybackPositionEstimator (0.1s 提前量 · 0.75x 减速防回跳)<br/>一次性换行定时 · NWPathMonitor · GlobalHotkeyService"]
    Model --> Lyrics["LyricsService<br/>(5s/15s 超时仲裁 · 跨语种匹配 · 本地 .lrc)"]
    Lyrics --> Cache["LyricsCache<br/>(64 内存 / 500 磁盘 LRU · 90% 批量淘汰 · 永久手选)"]
    Lyrics --> LRCLIB["LRCLIB"]
    Lyrics --> NetEase["网易云音乐<br/>(yrc · tlyric · romalrc)"]
    Lyrics --> Kugou["酷狗音乐<br/>(krc XOR+zlib · language)"]
    Model --> Sync["LyricsSyncEngine<br/>(二分查找 · nextTransitionTime · 逐字进度)"]
    Sync --> Panel["FloatingLyricsPanelController<br/>(NSPanel · 鼠标避让 · 多屏相对锚点)"]
    Sync --> MB["MenuBarLyricsController<br/>(刘海屏安全宽度 NSStatusItem)"]
    Sync --> Reader["FullLyricsWindowController<br/>(全文滚动 · 点击跳转)"]
    Model --> Updater["UpdateController -> UpdateService & UpdateInstaller<br/>(可信 HTTPS · Fail-Closed SHA-256 + Ed25519 · codesign)"]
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
4. 首次运行时跟随引导窗口授予「自动化」权限，以连接 Spotify。

> **关于 ad-hoc 签名与 macOS「自动化（TCC）」权限的说明**：默认 ad-hoc 签名（`CODESIGN_IDENTITY="-"`）会将代码签名标识绑定到每次构建的 `CDHash`，每次更新后 `CDHash` 均会变化，因此 macOS 可能会要求重新授权 Spotify 自动化权限。通过 `CODESIGN_IDENTITY` 使用固定的本地签名证书或 Apple `Developer ID Application` 证书签名即可跨版本更新稳定保留 TCC 权限。

### 从源码构建

需要 **macOS 14.0+** 与 **Swift 6.0+ / Xcode**。支持 **`arm64`**（默认）、**`x86_64`** 与 **`universal`** 架构构建。

```bash
git clone https://github.com/JoyceMkm/Lyrift.git
cd Lyrift

# 运行零警告单元测试与线程消毒器（Thread Sanitizer）检查
swift test -Xswiftc -warnings-as-errors
swift test --sanitize=thread

# 编译并签名校验 dist/Lyrift.app
# 用法：./scripts/build-app.sh [debug|release] [version] [arm64|x86_64|universal]
./scripts/build-app.sh release

# 打包发布用 dist/Lyrift-<version>-<arch>.dmg、.sha256（及可选公证与 .sig）
# 用法：./scripts/build-release.sh [version] [arm64|x86_64|universal]
./scripts/build-release.sh
```

### 代码签名、Apple 公证与 Ed25519 发布验签

- **Apple Events 权限配置（`Resources/Lyrift.entitlements`）**：
  声明 `com.apple.security.automation.apple-events`，确保开启 Hardened Runtime 后系统不会静默拦截发往 Spotify 的 Apple Events。`scripts/build-app.sh` 会在构建结束前同时校验 `codesign --verify --deep --strict` 与该 entitlement 是否存在。
- **Developer ID 代码签名（`CODESIGN_IDENTITY`）**：
  默认使用 ad-hoc 签名（`-`）。设置为本地持久代码签名证书或 Apple **`Developer ID Application: ...`** 证书时自动启用 Hardened Runtime（`--options runtime --timestamp`）并跨更新保持 TCC 权限稳定。另可通过 `BUILD_NUMBER` 自定义 `CFBundleVersion`（未设置时按版本号自动换算为数字）。
- **Apple 公证与票据装订（Notarization & Stapling）**：
  配合 Developer ID 签名时，提供以下任一组环境变量即可让 `scripts/build-release.sh` 在生成 `.sha256` 与 `.sig` 之前自动公证并装订 `Lyrift.app` 和 `.dmg`：
  - `NOTARYTOOL_KEYCHAIN_PROFILE`（通过 `xcrun notarytool store-credentials` 保存的钥匙串配置），或
  - `APPLE_ID` + `APPLE_TEAM_ID` + `APPLE_APP_SPECIFIC_PASSWORD`。
- **Fail-Closed Ed25519 更新验签（`scripts/ed25519-tool.swift`）**：
  生成离线签名密钥对（`0600` 权限，绝不覆盖已有文件）：
  ```bash
  swift scripts/ed25519-tool.swift generate ~/.secrets/lyrift-ed25519.key
  ```
  构建时传入 `LYRIFT_ED25519_PRIVATE_KEY_FILE`（或 `LYRIFT_ED25519_PRIVATE_KEY`，支持 32 字节原始密钥、Base64 32 字节种子或 RFC 8410 PKCS#8 PEM）：
  - `scripts/build-app.sh` 会自动推导公钥（或读取 `LYRIFT_ED25519_PUBLIC_KEY`）并写入 `Info.plist` 的 **`LyriftUpdatePublicKey`** 字段，使客户端对后续更新执行 Fail-Closed 验签。
  - `scripts/build-release.sh` 会对装订后的 `.dmg` 原始 32 字节 SHA-256 摘要签名并输出 `<dmg>.sig`。

  完整 Developer ID 签名 + 公证 + Ed25519 打包示例：
  ```bash
  CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
  NOTARYTOOL_KEYCHAIN_PROFILE="lyrift-notary" \
  LYRIFT_ED25519_PRIVATE_KEY_FILE="$HOME/.secrets/lyrift-ed25519.key" \
    ./scripts/build-release.sh 0.5.0 arm64
  ```

### GitHub Actions CI 与自动发布工作流

- **持续集成（`.github/workflows/ci.yml`）**：每次推送到 `main` 或发起 Pull Request 时，在 `macos-15` 依次执行：
  1. `swift build -Xswiftc -warnings-as-errors`
  2. `swift test -Xswiftc -warnings-as-errors`
  3. `swift test --sanitize=thread`（Thread Sanitizer 并发安全检测）
  4. `./scripts/build-app.sh release`（验证应用打包、签名与 Apple Events entitlement）
- **自动发布（`.github/workflows/release.yml`）**：推送 `v*` 标签（如 `v0.5.0`）时触发，运行 `swift test -Xswiftc -warnings-as-errors`，通过 `gh release view` 防止重复覆盖已有 Release，成对校验签名密钥（`CODESIGN_IDENTITY` 与 `MACOS_CERTIFICATE_P12_BASE64` + `MACOS_CERTIFICATE_PASSWORD`），将证书导入临时钥匙串，调用 `./scripts/build-release.sh "$VERSION" arm64`（可选公证 `APPLE_ID` / `APPLE_TEAM_ID` / `APPLE_APP_SPECIFIC_PASSWORD` 与 Ed25519 签名 `LYRIFT_ED25519_PRIVATE_KEY`），完成后自动清理临时钥匙串并发布 `.dmg`、`.dmg.sha256` 及可选 `.dmg.sig` 至 GitHub Releases。

---

## 隐私与权限说明

- **零统计、零埋点**，不收集任何使用数据、听歌记录或账号凭据。
- **仅申请 Spotify 自动化权限**：仅通过原生 Apple Events 读取播放进度、响应全文歌词点击跳转（`pPos`）以及可选播控按钮；仅在 Spotify 进程已运行时通信，绝不会擅自拉起 Spotify。
- **零辅助功能 / 输入监控权限**：全局快捷键基于 Carbon `RegisterEventHotKey` 实现，鼠标靠近避让仅在锁定悬浮窗可见时启用轻量级 AppKit 鼠标移动监听。
- **网络访问范围**：查询或搜索歌词时仅通过无盘缓存临时会话请求 `lrclib.net`、`music.163.com` 与 `lyrics.kugou.com`；检查或下载更新时仅连接官方仓库 `JoyceMkm/Lyrift` 对应的可信 GitHub 域名（`api.github.com`、`github.com`、`objects.githubusercontent.com`、`release-assets.githubusercontent.com`，可在设置中关闭自动检查）。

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
│   ├── ci.yml                              # macOS 零警告构建/测试、TSan 并发检测与发布包校验
│   └── release.yml                         # v* 标签测试、Developer ID 签名/公证、Ed25519 与 GitHub Release
├── assets/                                 # README 图标资源
├── Resources/
│   ├── AppIcon.icns                        # 编译后的 macOS 应用图标
│   ├── Info.plist                          # 应用包元数据与支持的本地化语言（en, zh-Hans）
│   ├── Lyrift.entitlements                 # Hardened Runtime 下 Spotify Apple Events 权限配置
│   ├── en.lproj/                           # 英文 InfoPlist 文案
│   └── zh-Hans.lproj/                      # 简体中文 InfoPlist 文案
├── Sources/
│   ├── LyriftCore/                         # 可独立测试的核心库（零 UI 依赖）
│   │   ├── BuildInfo.swift                 # 应用包与开发态统一版本号读取
│   │   ├── Cache/
│   │   │   └── LyricsCache.swift           # 64 内存 / 500 磁盘 LRU（90% 批量淘汰）、永久手选与单曲偏移
│   │   ├── Localization/
│   │   │   └── L10n.swift                  # 中英双语本地化词条（en / zh-Hans）
│   │   ├── Models/                         # AppSettings（6 套预设）、LyricsDocument（逐字/注音）、PlaybackState、Track
│   │   ├── Parsing/
│   │   │   ├── LRCParser.swift             # 增强 LRC（<mm:ss.xx>）、HTML 解码、制作信息过滤与 .lrc 序列化
│   │   │   └── KRCParser.swift             # 网易云 YRC 与酷狗 KRC（XOR + zlib）逐字及 [language] 解析器
│   │   ├── Providers/                      # LyricsProvider（5s/15s 仲裁、本地 .lrc）、LRCLIB、NetEase、Kugou
│   │   ├── Spotify/
│   │   │   ├── SpotifyBridge.swift         # AppleEventSpotifyBridge（AESendMessage、缓存 PID、3 属性快路径、pPos 跳转）
│   │   │   └── SpotifyPlaybackMonitor.swift # .deliverImmediately 通知、唤醒重同步与自适应合并轮询
│   │   ├── Sync/
│   │   │   ├── LyricsSyncEngine.swift      # 二分查找解析器、0.1s 视觉提前量与 nextTransitionTime
│   │   │   ├── PlaybackClock.swift         # 休眠安全 CLOCK_UPTIME_RAW 单调时钟
│   │   │   └── PlaybackPositionEstimator.swift # RTT 中点锚定与 0.75x 单调减速防回跳
│   │   └── Update/
│   │       ├── UpdateService.swift         # 可信 HTTPS GitHub Releases 检查器（临时 URLSession）
│   │       └── UpdateInstaller.swift       # Fail-Closed SHA-256 + Ed25519 验签、codesign 与原子替换
│   └── LyriftApp/                          # 原生 macOS 菜单栏应用（SwiftUI + AppKit）
│       ├── LyriftApp.swift                 # MenuBarExtra 入口与本地 ⌘ 快捷键监听
│       ├── AppModel.swift                  # @MainActor 状态机、一次性换行定时、全局快捷键与跳转串联
│       ├── Design/
│       │   └── LyriftDesign.swift          # 深/浅磨砂玻璃材质、缓存 CA 外阴影与弹窗动画门控
│       ├── Services/
│       │   ├── GlobalHotkeyService.swift   # 零 TCC 权限 Carbon RegisterEventHotKey 控制器
│       │   ├── LaunchAtLoginService.swift  # SMAppService 开机启动服务
│       │   ├── NetworkPathMonitor.swift    # NWPathMonitor 断网恢复自动重拉
│       │   └── UpdateController.swift      # 更新状态机与定时检查调度
│       ├── Views/                          # FloatingLyricsView、LyricsFormatting、MenuBarView（含拆分扩展）、SettingsView 与 SettingsWindowController
│       └── Window/
│           ├── FloatingLyricsPanelController.swift # 鼠标穿透 NSPanel、鼠标避让、多屏相对锚点与居中磁吸
│           ├── MenuBarLyricsController.swift       # 适配刘海屏的菜单栏实时歌词 NSStatusItem
│           ├── FullLyricsWindowController.swift    # 可滚动、支持点击跳转的全文歌词窗口
│           └── OnboardingWindowController.swift    # 一次性首次启动引导卡片
├── Tests/
│   ├── LyriftCoreTests/                    # 核心层单元测试（解析、同步、时钟/估计器、词库、缓存、Spotify、更新器）
│   └── LyriftAppTests/                     # AppModel、Option 门控、多屏锚点、快捷键、菜单栏歌词与本地化测试
└── scripts/
    ├── build-app.sh                        # 编译、同步版本号、嵌入 LyriftUpdatePublicKey 并签名校验 dist/Lyrift.app
    ├── build-release.sh                    # 可选公证装订，并打包 .dmg、.sha256 与可选 .sig
    └── ed25519-tool.swift                  # CryptoKit Ed25519 密钥生成（0600）、公钥提取与 DMG 签名工具
```

## License

基于 [MIT License](LICENSE) 开源。
