<div align="center">

<img src="assets/icon.png" width="112" height="112" alt="Lyrift App Icon" />

# Lyrift

**Lightweight native macOS floating desktop lyrics for Spotify.**

Zero API keys · Zero `sp_dc` cookies · Zero private `MediaRemote` APIs · ~1.3 MB DMG · Pure Swift 6

[![macOS](https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat&logo=apple&logoColor=white)](https://github.com/JoyceMkm/Lyrift/releases)
[![Arch](https://img.shields.io/badge/Arch-arm64%20%7C%20x86__64%20%7C%20universal-18181B?style=flat)](#build-from-source)
[![Swift](https://img.shields.io/badge/Swift-6.0%20Strict%20Concurrency-F05138?style=flat&logo=swift&logoColor=white)](#build-from-source)
[![Dependencies](https://img.shields.io/badge/Dependencies-Zero-22C55E?style=flat)](#architecture)
[![License](https://img.shields.io/badge/License-MIT-3B82F6?style=flat)](LICENSE)

**English** · [简体中文](README.zh-CN.md)

</div>

---

## Overview

**Lyrift** is a minimal, zero-dependency macOS menu bar app written purely in **Swift 6, SwiftUI, and AppKit (`NSPanel`)** that displays real-time synchronized floating lyrics for the **Spotify macOS desktop client**.

Unlike Electron overlays or tools relying on fragile Spotify session cookies or Apple private frameworks, Lyrift combines direct CoreServices Apple Events with concurrent public synced-lyrics providers (`LRCLIB` + `NetEase Cloud Music`) to stay fast, energy-efficient, and tiny.

---

## Why Lyrift?

- **Immune to macOS 15.4+ `MediaRemote` restrictions** — Never touches Apple's private `MediaRemote.framework`. Pairs `DistributedNotificationCenter` (`com.spotify.client.PlaybackStateChanged`) for instant track/state updates with thread-safe direct Apple Events (`AESendMessage` targeting Spotify's live PID, 1.5s timeout, 1/3/7-property two-tier polling) — no background `NSAppleScript`, no `osascript` subprocesses, never accidentally launches Spotify, and automatically ignores podcasts and ads (`spotify:episode:` / `spotify:ad:`).
- **No Spotify Developer account, OAuth, or `sp_dc` cookies** — Immune to Spotify's web-player TOTP / `color-lyrics` lockouts. Queries **LRCLIB** and **NetEase Cloud Music** concurrently with preference ordering, bilingual `tlyric` translation support, CJK Traditional/Simplified + bigram matching, and strict artist+duration guardrails against wrong-song matches.
- **Ultra-low energy & native macOS overlay (~1.3 MB DMG)** — Built on a non-activating borderless `NSPanel` that floats above fullscreen apps and across all Spaces without stealing focus. Uses an **event-driven next-line transition timer** (zero 80ms polling; completely paused when hidden, paused, or past the last line) and ships with full **English & Simplified Chinese** UI localization.
- **Smart, zero-friction interaction** — Click-through by default. Hold pure **`⌥ Option`** over/near the visible lyrics bar (or unlock from the menu bar) to drag directly from any lyric character, adjust per-track sync offset (`±0.5s`), scale font size (`A-`/`A+`), or control playback — carefully gated so normal `⌥` typing shortcuts never trigger accidental popups and Spotify-closed states stay quiet.
- **Resilient caching & network recovery** — Distinguishes network failures from missing lyrics with one-click retry and automatic reconnect recovery (`NWPathMonitor`), backed by a 64-track in-memory LRU cache, SHA-256-keyed 500-track disk LRU cache (30d synced / 24h plain / 10m negative TTLs), and independent per-track offset storage.
- **Hardened GitHub Releases self-updater** — Checks the official `JoyceMkm/Lyrift` repository over HTTPS with trusted-host validation, architecture-aware `.dmg` selection, fail-closed `.sha256` + optional CryptoKit Ed25519 `.dmg.sig` verification, strict `codesign --verify --deep --strict` + bundle ID checks, and atomic in-place `.app` swap with rollback safety.

---

## Architectural Comparison

| Capability | **Lyrift** | Typical `sp_dc` Cookie Fetchers | Private `MediaRemote` Tools | Electron / Web Overlays |
| :--- | :---: | :---: | :---: | :---: |
| Works on macOS 15.4+ without private-API hacks | Yes | Varies | Broken without trampoline | Varies |
| Zero login, zero API keys, zero session cookies | Yes | No (`sp_dc` + TOTP) | Yes | Often requires OAuth |
| Direct Apple Events (zero `osascript` / zero `MediaRemote`) | Yes | N/A | No | Varies |
| Event-driven next-line timer (zero fixed polling loop) | Yes | Varies | Varies | Rare |
| Native `NSPanel` fullscreen click-through | Yes | Varies | Varies | Limited / focus quirks |
| Bilingual lyrics (`LRCLIB` + `NetEase` concurrent) | Yes | Spotify-only | Varies | Varies |
| Distribution size | **~1.3 MB DMG** | 5–30 MB | 5–20 MB | 80–200+ MB |
| External runtime dependencies | **Zero** | Multiple | Perl trampoline / CLI | Chromium + Node |

---

## Features

- **Display, Localization & Styling**
  - **Bilingual UI**: Automatic **English** and **Simplified Chinese** (`en` / `zh-Hans`) localization following macOS system language preferences.
  - **Optical Floating HUD**: Non-activating frosted glass pill (`NSVisualEffectView`) or Transparent background with depth-glide line transitions, supporting Dual-line scrolling (active line + next line or translation) and Single-line minimal modes.
  - **Typography**: 5 font families (Rounded, System Default, PingFang SC, Serif, Monospaced), 4 font weights, smooth **14–60 pt** scaling with center-bottom anchoring (zero horizontal drift).
  - **Colors & Readability**: Quick color swatches + full RGB/opacity `ColorPicker` for primary and secondary/translation text; 3-level text edge treatment (**None**, **Soft Shadow**, **Crisp Outline**).
  - **Control Center Menu Bar & Native Settings**: Control Center-style menu bar popover (animated equalizer & live progress micro-bar) paired with a 3-tab native `NSToolbar` Settings window (**Appearance / Overlay / General**) featuring a **4-wallpaper live stage preview**, **5 style presets + Restore Defaults**, **Launch at Login (`SMAppService`)**, and debounced settings persistence.
- **Spotify IPC & Playback Sync**
  - **Direct Apple Events**: Sends thread-safe `AESendMessage` events on a dedicated background queue to Spotify's live `pid_t` with a 1.5s timeout — zero main-thread stalls, zero `osascript` spawning, and two-tier property polling (1 property when stopped, 3 on unchanged track ID, 7 on track change).
  - **Podcast & Ad Filtering**: Automatically detects `spotify:episode:` and `spotify:ad:` items and skips lyrics queries cleanly.
  - **Event-Driven Line Scheduling**: Resolves exact `nextTransitionTime` via binary search and sleeps until the next lyric boundary — zero 80ms polling and zero timer wakeups when paused or hidden.
- **Lyrics Pipeline & Resilient Cache**
  - **Concurrent Providers**: Queries **LRCLIB** and **NetEase Cloud Music** in parallel (`withTaskGroup`), selecting `.synced > .instrumental > .plain` according to user preference (`Auto`, `NetEase First`, `LRCLIB Only`).
  - **Accurate Matching**: Traditional/Simplified Chinese normalization, CJK/spaceless bigram Dice similarity, title cleanup (preserving `(Without You)` and duo names like `Simon & Garfunkel`), and artist + duration guardrails to block same-title wrong-song matches.
  - **Full LRC Parser**: Supports `[mm:ss.xx]`–`[mm:ss.xxxx]`, multi-timestamp expansion, inline enhanced-LRC tag stripping, `[offset:ms]`, intro credit filtering, interleaved bilingual lines, and offset-aligned `tlyric` merging.
  - **Network Retry & Auto-Recovery**: Never caches transient network/provider errors as "not found"; exposes retry UI and automatically retries when network connectivity is restored (`NWPathMonitor`).
  - **Bounded Offline Cache**: 64-track in-memory LRU + 500-track SHA-256-keyed disk LRU (`~/Library/Caches/Lyrift/lyrics`) with TTLs (**30 days** synced/instrumental, **24 hours** plain, **10 minutes** in-memory negative cache), plus independent per-track offsets (`~/Library/Application Support/Lyrift/offsets.json`).
- **Trusted Self-Update**
  - Checks only the official **`JoyceMkm/Lyrift`** GitHub Releases feed (custom repository override removed for supply-chain safety) on launch and every 24 hours (when enabled) or on demand, with visible error & retry states in the menu bar.
  - Enforces HTTPS + trusted GitHub host allowlist validation (including redirects), CPU-architecture DMG matching (`arm64` / `x86_64` / `universal`), fail-closed exact `.sha256` verification, optional CryptoKit **Ed25519** `.dmg.sig` verification, App Translocation & writability checks, `CFBundleIdentifier` + `codesign --verify --deep --strict`, and atomic bundle swap with rollback.

---

## Keyboard Shortcuts

| Action | Shortcut |
| :--- | :--- |
| Open Settings | `⌘ ,` |
| Switch Settings Tabs (Appearance / Overlay / General) | `⌘ 1` / `⌘ 2` / `⌘ 3` |
| Zoom In / Out / Reset Font Size | `⌘ +` / `⌘ -` / `⌘ 0` |
| Temporarily Drag, Scale & Adjust Offset | Hold pure `⌥ Option` over/near visible lyrics |
| Open Settings from Unlocked Lyrics Bar | Double-click lyrics |
| Close Settings Window | `⌘ W` |

---

## Architecture

```mermaid
flowchart LR
    Spotify["Spotify.app (Desktop)"] -->|"DistributedNotificationCenter<br/>PlaybackStateChanged"| Monitor["SpotifyPlaybackMonitor<br/>(Lock-Safe State & Generation Guard)"]
    Spotify <-->|"Direct Apple Events (AESendMessage)<br/>Live PID · 1.5s Timeout · 1/3/7-Prop Poll"| Bridge["AppleScriptSpotifyBridge"]
    Bridge <--> Monitor
    Monitor --> Model["AppModel (@MainActor)<br/>NWPathMonitor · Event-Driven Timer"]
    Model --> Lyrics["LyricsService<br/>(Concurrent Lookup · Guardrails · CJK Match)"]
    Lyrics --> Cache["LyricsCache<br/>(64 RAM LRU · 500 SHA-256 Disk LRU · TTLs)"]
    Lyrics --> LRCLIB["LRCLIB API"]
    Lyrics --> NetEase["NetEase Cloud Music"]
    Model --> Sync["LyricsSyncEngine<br/>(Binary Search · nextTransitionTime)"]
    Sync --> Panel["FloatingLyricsPanel<br/>(Click-through NSPanel · Smart ⌥ · en/zh-Hans)"]
    Model --> Updater["UpdateService & UpdateInstaller<br/>(Trusted HTTPS · SHA-256/Ed25519 · codesign)"]
```

---

## Installation

### Download Release (Recommended)

1. Download **`Lyrift-<version>-arm64.dmg`** from [GitHub Releases](https://github.com/JoyceMkm/Lyrift/releases/latest).
2. Open the `.dmg` and drag **`Lyrift.app`** into **`Applications`**.
3. If the release uses ad-hoc code signing (not notarized with an Apple Developer ID), macOS Gatekeeper may warn on first launch. Clear the quarantine attribute once:
   ```bash
   xattr -cr /Applications/Lyrift.app
   ```
   *(Or right-click `Lyrift.app` in Finder and choose **Open**.)*
4. On first run, allow macOS **Automation** permission for Lyrift to communicate with Spotify.

> **Note on ad-hoc signing & macOS Automation (TCC) permissions:** Ad-hoc signatures (`CODESIGN_IDENTITY="-"`) bind macOS code-signing identity to each build's `CDHash`, which changes on every new release. Because of this, macOS may ask you to re-grant Spotify **Automation** permission after updating an ad-hoc-signed build. Building with a persistent local signing certificate or Apple `Developer ID Application` certificate via `CODESIGN_IDENTITY` preserves TCC permissions across updates (see below).

### Build from Source

Requires **macOS 14.0+** and **Swift 6.0+ / Xcode**. Supports **`arm64`** (default), **`x86_64`**, and **`universal`** builds.

```bash
git clone https://github.com/JoyceMkm/Lyrift.git
cd Lyrift

# Run unit tests (LRC parser, sync engine, providers, cache, Spotify monitor, updater, app model)
swift test

# Build & verify app bundle -> dist/Lyrift.app
# Usage: ./scripts/build-app.sh [debug|release] [version] [arm64|x86_64|universal]
./scripts/build-app.sh release

# Build release DMG + .sha256 (+ optional .sig) -> dist/Lyrift-<version>-<arch>.dmg
# Usage: ./scripts/build-release.sh [version] [arm64|x86_64|universal]
./scripts/build-release.sh
```

### Code Signing & Ed25519 Release Verification

- **Persistent Code Signing (`CODESIGN_IDENTITY`)**:
  By default, `scripts/build-app.sh` and `scripts/build-release.sh` use ad-hoc signing (`CODESIGN_IDENTITY="-"`). To keep macOS TCC Automation permissions intact across rebuilds and updates — or to distribute publicly with Hardened Runtime (`--options runtime --timestamp`) — set `CODESIGN_IDENTITY` to a persistent local self-signed Code Signing certificate (created in Keychain Access) or an Apple **`Developer ID Application: ...`** certificate:
  ```bash
  CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
    ./scripts/build-release.sh 0.3.0 arm64
  ```
  Both scripts enforce `codesign --verify --deep --strict` before completing.
- **Ed25519 Release Signatures (`LYRIFT_ED25519_PRIVATE_KEY_FILE`)**:
  To generate a companion `.dmg.sig` signature (signing the raw 32-byte SHA-256 digest of the DMG using CryptoKit Ed25519), provide a 32-byte raw key, Base64-encoded 32-byte seed, or RFC 8410 PKCS#8 PEM file:
  ```bash
  LYRIFT_ED25519_PRIVATE_KEY_FILE="/path/to/lyrift-ed25519.pem" \
    ./scripts/build-release.sh 0.3.0 arm64
  ```
  *(In CI environments, `LYRIFT_ED25519_PRIVATE_KEY` is also accepted directly as an environment secret.)*

### GitHub Actions CI & Release Workflows

- **CI (`.github/workflows/ci.yml`)**: Runs `swift build` and `swift test` on `macos-15` for every push to `main` and every pull request.
- **Release (`.github/workflows/release.yml`)**: Triggered on pushing a `v*` tag (e.g. `v0.3.0`). Runs `swift test`, invokes `./scripts/build-release.sh "$VERSION" arm64` using optional `CODESIGN_IDENTITY` and `LYRIFT_ED25519_PRIVATE_KEY` repository secrets, and publishes the `.dmg`, `.dmg.sha256`, and optional `.dmg.sig` assets to GitHub Releases (automatically marking tags containing `-` as prereleases).

---

## Privacy & Permissions

- **Zero telemetry or analytics**. Lyrift never collects usage data or credentials.
- **Automation permission (Spotify only)**: Used strictly via direct Apple Events to read playback state/position, correct seek drift, and trigger optional play/pause/skip buttons. Lyrift targets Spotify only when its process is already running and never launches it unexpectedly.
- **Network requests**: Connects only to `lrclib.net` and `music.163.com` (via ephemeral, cache-free sessions) to fetch lyrics, and to trusted GitHub hosts (`api.github.com`, `github.com`, `objects.githubusercontent.com`, `release-assets.githubusercontent.com`) when checking or downloading updates from `JoyceMkm/Lyrift` (auto-check can be toggled off in Settings).

---

## Requirements & Scope

- **Supported OS**: macOS 14.0+ (Sonoma, Sequoia, and newer).
- **Supported Architectures**: Apple Silicon (`arm64`) prebuilt releases; source builds support `arm64`, `x86_64`, and `universal`.
- **Supported Player**: **Spotify macOS desktop application** (browser web player is not currently supported).
- **Bundle Identifier**: `com.lyrift.app`.

---

## Project Structure

```text
├── .github/workflows/
│   ├── ci.yml                # macOS build & test workflow (push to main / PR)
│   └── release.yml           # v* tag test, DMG/SHA256/Ed25519 build & GitHub Release workflow
├── assets/                   # README icon assets
├── Resources/
│   ├── AppIcon.icns          # Compiled macOS app icon
│   ├── Info.plist            # Bundle metadata & supported localizations (en, zh-Hans)
│   ├── en.lproj/             # English InfoPlist strings (Automation usage description)
│   └── zh-Hans.lproj/        # Simplified Chinese InfoPlist strings
├── Sources/
│   ├── LyriftCore/           # Testable core library (zero UI dependencies)
│   │   ├── Cache/            # 64-item RAM LRU + 500-item SHA-256 disk LRU, TTLs & offsets
│   │   ├── Localization/     # Bilingual en / zh-Hans string localization (L10n)
│   │   ├── Models/           # Track (podcast/ad filter, SHA-256 keys), PlaybackState, Settings
│   │   ├── Parsing/          # Enhanced LRC parser, credit filter & offset-aligned tlyric merge
│   │   ├── Providers/        # Concurrent LRCLIB + NetEase lookup & CJK/guardrail matcher
│   │   ├── Spotify/          # DistributedNotificationCenter + direct AESendMessage bridge
│   │   ├── Sync/             # Binary-search resolver & event-driven nextTransitionTime
│   │   └── Update/           # Trusted HTTPS GitHub Releases checker, SHA-256/Ed25519 & swapper
│   └── LyriftApp/            # macOS menu bar app, event-driven NSPanel overlay & Settings UI
├── Tests/
│   ├── LyriftCoreTests/      # Core unit tests (parser, sync, matcher, cache, Spotify, updater)
│   └── LyriftAppTests/       # AppModel state-machine, timer, Option gating & L10n tests
└── scripts/
    ├── build-app.sh          # Builds, version-syncs & signs/verifies dist/Lyrift.app
    └── build-release.sh      # Packages dist/Lyrift-<version>-<arch>.dmg, .sha256 & optional .sig
```

## License

Released under the [MIT License](LICENSE).
