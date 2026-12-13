<div align="center">

<img src="assets/icon.png" width="112" height="112" alt="Lyrift App Icon" />

# Lyrift

**Lightweight native macOS floating desktop lyrics for Spotify.**

Zero API keys · Zero `sp_dc` cookies · Zero private `MediaRemote` APIs · ~1.3 MB DMG · Pure Swift 6

[![macOS](https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat&logo=apple&logoColor=white)](https://github.com/JoyceMkm/Lyrift/releases)
[![Arch](https://img.shields.io/badge/Arch-Apple%20Silicon%20(arm64)-18181B?style=flat)](https://github.com/JoyceMkm/Lyrift/releases)
[![Swift](https://img.shields.io/badge/Swift-6.0%20Strict%20Concurrency-F05138?style=flat&logo=swift&logoColor=white)](#build-from-source)
[![Dependencies](https://img.shields.io/badge/Dependencies-Zero-22C55E?style=flat)](#architecture)
[![License](https://img.shields.io/badge/License-MIT-3B82F6?style=flat)](LICENSE)

**English** · [简体中文](README.zh-CN.md)

</div>

---

## Overview

**Lyrift** is a minimal, zero-dependency macOS menu bar app written purely in **Swift 6, SwiftUI, and AppKit (`NSPanel`)** that displays real-time synchronized floating lyrics for the **Spotify macOS desktop client**.

Unlike Electron overlays or tools relying on fragile Spotify session cookies or Apple private frameworks, Lyrift combines Spotify's official macOS scripting interface with public synced-lyrics providers (`LRCLIB` + `NetEase Cloud Music`) to stay fast, stable, and tiny.

---

## Why Lyrift?

- **Immune to macOS 15.4+ `MediaRemote` restrictions** — Does not touch Apple's private `MediaRemote.framework` (blocked for third-party binaries since macOS 15.4). Uses `DistributedNotificationCenter` (`com.spotify.client.PlaybackStateChanged`) for instant track/state updates paired with lightweight pre-compiled `NSAppleScript` drift correction.
- **No Spotify Developer account, OAuth, or `sp_dc` cookies** — Immune to Spotify's web-player TOTP / `color-lyrics` lockouts. Fetches synced lyrics directly from **LRCLIB** with automatic **NetEase Cloud Music** fallback (including bilingual `tlyric` translations for CJK and international tracks).
- **True native macOS overlay (~1.3 MB DMG)** — Built on a non-activating borderless `NSPanel` that floats above fullscreen apps and across all Spaces without stealing keyboard focus. Click-through by default so it never blocks your editor or browser.
- **Zero-friction positioning & timing** — Hold **`⌥ Option`** (or unlock from the menu bar) to drag directly from any lyric character, adjust sync offset (`±0.5s`, remembered per track), scale font size (`A-`/`A+`), or control playback. Center-bottom anchoring guarantees zero horizontal drift when resizing or changing fonts.
- **Long-uptime memory hygiene** — Strict Swift 6 concurrency, explicit `autoreleasepool` isolation around AppleScript calls, a bounded 64-track in-memory LRU cache backed by offline disk storage, and idle timer suspension when paused.
- **Built-in GitHub Releases self-updater** — Checks releases automatically or on demand, verifies `SHA256` and bundle identifier, and performs an atomic in-place `.app` swap with rollback safety and automatic relaunch.

---

## Architectural Comparison

| Capability | **Lyrift** | Typical `sp_dc` Cookie Fetchers | Private `MediaRemote` Tools | Electron / Web Overlays |
| :--- | :---: | :---: | :---: | :---: |
| Works on macOS 15.4+ without private-API hacks | Yes | Varies | Broken without trampoline | Varies |
| Zero login, zero API keys, zero session cookies | Yes | No (`sp_dc` + TOTP) | Yes | Often requires OAuth |
| Native `NSPanel` fullscreen click-through | Yes | Varies | Varies | Limited / focus quirks |
| Bilingual lyrics (`LRCLIB` + `NetEase` fallback) | Yes | Spotify-only | Varies | Varies |
| Distribution size | **~1.3 MB DMG** | 5–30 MB | 5–20 MB | 80–200+ MB |
| External runtime dependencies | **Zero** | Multiple | Perl trampoline / CLI | Chromium + Node |

---

## Features

- **Display & Styling**
  - **Modes**: Dual-line scrolling (active line + next line or translation) and Single-line minimal.
  - **Typography**: 5 font families (Rounded, System Default, PingFang SC, Serif, Monospaced), 4 font weights, smooth **14–60 pt** scaling.
  - **Colors & Readability**: Quick color swatches + full RGB/opacity `ColorPicker` for both primary and secondary/translation text; Frosted Glass (`NSVisualEffectView`) or Transparent background; 3-level text edge treatment (**None**, **Soft Shadow**, **Crisp Outline**) tuned for both light and dark workspaces.
  - **Live Preview**: Two-tab native settings window (**Appearance** / **General**) with live lyrics preview.
- **Sync & Lyrics Pipeline**
  - Full LRC parser: `[mm:ss.xx]`, `[mm:ss.xxx]`, multi-timestamp expansion, inline enhanced-LRC tag stripping, `[offset:ms]`, interleaved bilingual lines, and tolerance-matched `tlyric` merging.
  - Smart fuzzy scoring across track title, cleaned title (stripping `Remastered` / `feat.`), artist, and duration proximity.
  - Offline JSON cache (`~/Library/Caches/Lyrift/lyrics`) with independent per-track offset storage (`~/Library/Application Support/Lyrift/offsets.json`).
- **Self-Update**
  - Checks `JoyceMkm/Lyrift` (configurable in Settings) via GitHub Releases API, downloads the `arm64` `.dmg`, verifies `.sha256`, atomically replaces `Lyrift.app`, and relaunches.

---

## Keyboard Shortcuts

| Action | Shortcut |
| :--- | :--- |
| Open Settings | `⌘ ,` |
| Zoom In / Out / Reset Font Size | `⌘ +` / `⌘ -` / `⌘ 0` |
| Temporarily Drag, Scale & Adjust Offset | Hold `⌥ Option` |
| Open Settings from Unlocked Lyrics Bar | Double-click lyrics |
| Close Settings Window | `⌘ W` |

---

## Architecture

```mermaid
flowchart LR
    Spotify["Spotify.app (Desktop)"] -->|"DistributedNotificationCenter<br/>PlaybackStateChanged"| Monitor["SpotifyPlaybackMonitor"]
    Spotify <-->|"Low-freq pre-compiled NSAppleScript<br/>(drift/seek sync & controls)"| Bridge["AppleScriptSpotifyBridge"]
    Bridge <--> Monitor
    Monitor --> Model["AppModel (@MainActor)"]
    Model --> Lyrics["LyricsService"]
    Lyrics --> Cache["LyricsCache<br/>(64-item LRU + Disk JSON)"]
    Lyrics --> LRCLIB["LRCLIB API"]
    Lyrics --> NetEase["NetEase Cloud Music"]
    Model --> Sync["LyricsSyncEngine<br/>(Binary Search + Offset)"]
    Sync --> Panel["FloatingLyricsPanel<br/>(Click-through NSPanel + SwiftUI)"]
    Model --> Updater["UpdateService & UpdateInstaller<br/>(GitHub Releases + SHA256 Swap)"]
```

---

## Installation

### Download Release (Recommended)

1. Download **`Lyrift-0.1.0-arm64.dmg`** from [GitHub Releases](https://github.com/JoyceMkm/Lyrift/releases/latest).
2. Open the `.dmg` and drag **`Lyrift.app`** into **`Applications`**.
3. Because v0.1.0 uses local ad-hoc code signing (not yet notarized with a paid Apple Developer ID), macOS Gatekeeper may warn on first launch. Clear the quarantine flag once:
   ```bash
   xattr -cr /Applications/Lyrift.app
   ```
   *(Or right-click `Lyrift.app` in Finder and choose **Open**.)*
4. On first run, allow macOS **Automation** permission for Lyrift to communicate with Spotify.

### Build from Source

Requires **macOS 14.0+**, **Apple Silicon (`arm64`)**, and **Swift 6.0+ / Xcode**.

```bash
git clone https://github.com/JoyceMkm/Lyrift.git
cd Lyrift

# Run unit tests (LRC parser, sync engine, providers, cache LRU, updater)
swift test

# Build signed app bundle -> dist/Lyrift.app
./scripts/build-app.sh release

# Build release DMG + SHA256 -> dist/Lyrift-0.1.0-arm64.dmg
./scripts/build-release.sh
```

---

## Privacy & Permissions

- **Zero telemetry or analytics**. Lyrift never collects usage data or credentials.
- **Automation permission (Spotify only)**: Used strictly to read initial playback state/position, correct seek drift, and wire optional play/pause/skip buttons. Lyrift checks whether Spotify is running before sending events so it never launches Spotify unexpectedly.
- **Network requests**: Only connects to `lrclib.net` and `music.163.com` to fetch lyrics, and `api.github.com` when checking for updates (can be toggled off in Settings).

---

## Requirements & Scope

- **Supported OS**: macOS 14.0+ (Sonoma, Sequoia, and newer) on **Apple Silicon (`arm64`)**.
- **Supported Player**: **Spotify macOS desktop application** (browser web player is not currently supported).
- **Code Signing**: Ad-hoc signed with stable bundle ID `com.lyrift.app`.

---

## Project Structure

```text
├── assets/                   # README icon assets
├── Resources/
│   ├── AppIcon.icns          # Compiled macOS app icon
│   └── Info.plist            # Bundle metadata & Automation usage description
├── Sources/
│   ├── LyriftCore/           # Testable core library (no UI dependencies)
│   │   ├── Cache/            # Bounded LRU + disk JSON cache & per-track offsets
│   │   ├── Models/           # Track, PlaybackState, LyricsDocument, AppSettings
│   │   ├── Parsing/          # Standard, millisecond, multi-tag & bilingual LRC parser
│   │   ├── Providers/        # LRCLIB + NetEase Cloud Music providers & fuzzy scorer
│   │   ├── Spotify/          # DistributedNotificationCenter + pre-compiled AppleScript bridge
│   │   ├── Sync/             # Binary-search line resolver & drift threshold logic
│   │   └── Update/           # GitHub Releases SemVer checker & atomic DMG swap installer
│   └── LyriftApp/            # macOS menu bar app, NSPanel overlay & tabbed Settings UI
├── Tests/
│   └── LyriftCoreTests/      # Unit test suite (swift test)
└── scripts/
    ├── build-app.sh          # Builds & ad-hoc signs dist/Lyrift.app
    └── build-release.sh      # Packages dist/Lyrift-<version>-arm64.dmg + .sha256
```

## License

Released under the [MIT License](LICENSE).
