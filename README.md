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

**Lyrift** is a native, zero-dependency macOS menu bar app written purely in **Swift 6, SwiftUI, and AppKit (`NSPanel`)** that delivers real-time floating lyrics, optional menu bar inline lyrics, and a scrollable full-lyrics reader for the **Spotify macOS desktop client**.

Instead of Electron shells, fragile Spotify web-player cookies, or Apple private frameworks, Lyrift pairs direct CoreServices Apple Events (`AESendMessage`) and a sleep-safe monotonic sync pipeline with concurrent multi-provider lyrics arbitration (**LRCLIB** + **NetEase Cloud Music** + **Kugou Music** + **Local `.lrc`**), syllable-level karaoke parsing (`yrc` / `krc` / enhanced LRC), and fail-closed SHA-256 + Ed25519 self-updates.

---

## Why Lyrift?

- **Immune to macOS 15.4+ `MediaRemote` restrictions** — Never touches Apple's private `MediaRemote.framework`, never spawns `osascript`, and never runs `NSAppleScript` on a background thread. `AppleEventSpotifyBridge` sends thread-safe `AESendMessage` calls on a dedicated serial queue targeting Spotify's cached live `pid_t` (`1.5s` timeout, 3-property fast-path metadata reuse, `pPos` `setd` click-to-seek, silent `AEDeterminePermissionToAutomateTarget` TCC auto-recovery), paired with `.deliverImmediately` `DistributedNotificationCenter` events, sleep-safe `CLOCK_UPTIME_RAW` interpolation, and automatic podcast/ad filtering (`spotify:episode:` / `spotify:ad:`).
- **No Spotify Developer account, OAuth, or `sp_dc` cookies** — Immune to Spotify web-player TOTP / `color-lyrics` lockouts. Arbitrates **LRCLIB**, **NetEase Cloud Music** (`yrc` word-sync, `tlyric` translation, `romalrc` pronunciation), and **Kugou Music** (`krc` XOR+zlib word-sync and `[language]` tracks) concurrently with `5s` soft / `15s` hard deadlines, bounded search budgets, cross-script matching (`Mao Buyi` ↔ `毛不易`, `Hikaru Utada` ↔ `宇多田ヒカル`), **Local `.lrc`** auto-discovery/import/export, and an inline manual lyrics picker.
- **Zero-overhead playback sync & ~0% idle CPU** — Uses `PlaybackPositionEstimator` (`0.1s` display lead, RTT-midpoint timestamping, monotonic `0.75×` backward slew, `0.025s` drift resync) and an event-driven one-shot line transition `Timer` scheduled strictly to `nextTransitionTime` — zero high-frequency polling, completely paused when hidden or paused, with hidden-popover animation gating, cached CoreAnimation outer shadows, and Settings window memory reclamation on close.
- **Unobtrusive desktop HUD, Menu Bar lyrics & Full Lyrics Reader** — Click-through by default with **Smart Cursor Dodge** (auto-fades under your pointer, zero Accessibility TCC), **Per-Display Relative Anchors** with `±10pt` Magnetic Center Snap, **6 optical presets** (including **Light Frosted** for bright wallpapers), optional **Menu Bar Inline Lyrics** (MacBook notch-safe width clamping), a **Full Lyrics Reader** with click-to-seek, and **Carbon Global Hotkeys** (zero Accessibility / Input Monitoring TCC).
- **Resilient caching & permanent manual choices** — Stores manual picks and imported `.lrc` files permanently in `~/Library/Application Support/Lyrift/selections` (no TTL, survives Clear Cache), backed by a 64-track RAM LRU + 500-track SHA-256 disk LRU with 90% low-water batch eviction, `10m` partial-lookup rechecks, independent per-track offsets, Global Audio Offset (`-5.0s…+5.0s`), and automatic reconnect retry via `NWPathMonitor`.
- **Hardened GitHub Releases self-updater** — Connects only to `JoyceMkm/Lyrift` over HTTPS via ephemeral cache-free sessions with trusted-host redirect validation, architecture-aware `.dmg` selection, fail-closed `.sha256` + CryptoKit **Ed25519** `.dmg.sig` verification against an auto-embedded `LyriftUpdatePublicKey`, `codesign --verify --deep --strict`, and atomic bundle swap with rollback.

---

## Architectural Comparison

| Capability | **Lyrift** | Typical `sp_dc` Cookie Fetchers | Private `MediaRemote` Tools | Electron / Web Overlays |
| :--- | :---: | :---: | :---: | :---: |
| Works on macOS 15.4+ without private-API hacks | Yes | Varies | Broken without trampoline | Varies |
| Zero login, zero API keys, zero session cookies | Yes | No (`sp_dc` + TOTP) | Yes | Often requires OAuth |
| Direct Apple Events (`AESendMessage`, zero `osascript`) | Yes | N/A | No | Varies |
| Sleep-safe monotonic clock, slew estimator & one-shot timer | Yes | Varies | Varies | Rare |
| Native `NSPanel` HUD + Menu Bar lyrics + Full Reader | Yes | Varies | Varies | Limited / focus quirks |
| Global hotkeys & Smart Cursor Dodge with zero Accessibility TCC | Yes | Rare | Rare | Rare |
| Multi-source word-sync (`LRCLIB` + `NetEase` + `Kugou` + Local `.lrc`) | Yes | Spotify-only | Varies | Varies |
| Distribution size | **~1.3 MB DMG** | 5–30 MB | 5–20 MB | 80–200+ MB |
| External runtime dependencies | **Zero** | Multiple | Perl trampoline / CLI | Chromium + Node |

---

## Features

### Sync & Zero-Overhead Playback Architecture

- **Direct Apple Events (`AppleEventSpotifyBridge`)**: Sends `AESendMessage` calls on a dedicated serial background queue targeting Spotify's cached live `pid_t` (`1.5s` timeout, automatic PID invalidation & single retry on `-600`/`-609`). Uses two-tier property reads (1 property when stopped, 3-property fast-path metadata reuse on unchanged track ID, 7 properties on track change), supports `core`/`setd` on `pPos` for click-to-seek, and silently probes Automation permission recovery via `AEDeterminePermissionToAutomateTarget` without triggering popups or launching Spotify.
- **Sleep-Safe Clock & Smooth Position Estimator**: `PlaybackClock` uses Darwin `CLOCK_UPTIME_RAW` (pauses during macOS sleep and ignores NTP/wall-clock shifts), paired with immediate resync on `NSWorkspace.didWakeNotification` and `screensDidWakeNotification`. `PlaybackPositionEstimator` combines RTT-midpoint timestamping (re-reading replies slower than `120ms`), a `0.1s` display lead, instant forward catch-up, monotonic `0.75×` backward slew (preventing small drift corrections from flashing the previous line back), and a `0.025s` drift resync threshold (plus capped `0.1s` uncertainty allowance).
- **Instant Notifications & Adaptive Coalesced Polling**: Registers `com.spotify.client.PlaybackStateChanged` with `.deliverImmediately` so notifications arrive immediately even while Lyrift is inactive, followed by `200ms` + `700ms` dual track-start confirmation. Background drift checks use `ContinuousClock` coalesced sleeps: `1.5s` (`150ms` tolerance) while Spotify is frontmost or during the 6-second focus/track-change/wake boost window, `3s` (`300ms` tolerance) during steady background playback, `10s` paused/stopped, `15s` not running, and `30s` permission denied.
- **Event-Driven Line Scheduling (~0% Idle CPU)**: `LyricsSyncEngine` resolves exact `nextTransitionTime` via binary search and schedules a single-shot `Timer` via `PlaybackPositionEstimator.timeUntil(...)`. The timer runs only while floating lyrics, menu bar lyrics, or the Full Lyrics Reader is active, and stops completely when paused, hidden, or past the last line. Podcasts (`spotify:episode:`) and ads (`spotify:ad:`) are automatically ignored.

### Multi-Source Lyrics, Word-Sync Karaoke, Romaji & Local `.lrc`

- **Concurrent Multi-Provider Arbitration**: Queries **LRCLIB**, **NetEase Cloud Music**, and **Kugou Music** in parallel (`withTaskGroup`) with `5s` soft / `15s` hard deadlines, early finish once a synced hit is unbeatable by pending providers, and bounded auto-search budgets (`≤ 4` queries per provider), ranking `.synced > .instrumental > .plain` according to user preference (`Auto`, `NetEase First`, `Kugou First`, `LRCLIB Only`).
- **Word-Sync Karaoke, Translations & Romaji**:
  - **NetEase Cloud Music**: Parses syllable/word-timed `yrc` lyrics alongside `tlyric` translations and `romalrc` Romaji/pronunciation tracks.
  - **Kugou Music**: Decodes `krc1` payloads (16-byte XOR + built-in `zlib` inflate with zip-bomb bounds) for word-timed karaoke plus `[language]` translation/romanization tracks, with automatic `lrc` fallback and resilient UTF-8 / UTF-16 / GB18030 text decoding.
  - **Enhanced & Standard LRC**: Parses `<mm:ss.xx>` inline word timing tags, 1–6 digit fractional timestamps, multi-timestamp expansion, `[offset:ms]`, HTML entity unescaping, intro credit filtering, and offset-aligned bilingual merging.
- **Cross-Script Matching & Guardrails**: Normalizes Traditional/Simplified Chinese, applies script-boundary-aware romanization (`Mao Buyi` ↔ `毛不易`, `Hikaru Utada` ↔ `宇多田ヒカル`), scores song/artist aliases and subtitle-stripped variants, and enforces strict artist + duration guardrails (`3s` same-edit tier) to prevent wrong-song matches.
- **Local `.lrc` Auto-Discovery & Import / Export**: Automatically discovers `.lrc` files in `~/Library/Application Support/Lyrift/LocalLyrics/` before hitting the network (matching `{diskCacheKey}.lrc`, `{Artist} - {Title}.lrc`, `{Title}.lrc`, and cleaned title/artist fallbacks). Import any `.lrc` file to pin it to the current track, or export any loaded lyrics document as standard `.lrc` from the Menu Bar or Full Lyrics Reader.
- **Manual Lyrics Search & Resilient Cache**:
  - Inline manual search & candidate picker in the Menu Bar popover (inspect provider, album, duration, and synced/plain badges).
  - **Permanent Manual Selections**: Stored in `~/Library/Application Support/Lyrift/selections` with **no TTL** — survives Clear Cache and provider preference changes, and resets only when you click **Re-match / Restore Automatic Lyrics**.
  - **Bounded Disk & Memory Cache**: 64-track RAM LRU + 500-track SHA-256-keyed disk LRU (`~/Library/Caches/Lyrift/lyrics`) with zero-syscall memory hits, 1-hour-throttled mtime updates, **90% low-water batch disk eviction**, corrupt `.json` self-cleanup, **30-day** synced/instrumental TTL, **24-hour** plain TTL, **10-minute** negative cache, and **10-minute** partial-lookup rechecks (serving cached lyrics immediately while refreshing providers that previously failed or timed out).
  - **Offsets & Auto-Recovery**: Per-track timing offsets persist (debounced) to `~/Library/Application Support/Lyrift/offsets.json` with unreadable-file backup; transient network errors are never negatively cached and automatically retry on reconnect via `NWPathMonitor`.

### Desktop HUD, Menu Bar Inline Lyrics, Full Lyrics Reader & Settings

- **Optical Floating HUD & 6 Presets**: Non-activating borderless `NSPanel` floating over fullscreen apps and across all Spaces without stealing focus. Includes **6 optical presets** — **Frosted Glass**, **Cinema**, **Minimal**, **Warm Vinyl**, **Cool Mist**, and **Light Frosted** (crisp dark ink on bright frosted glass for light wallpapers) — plus Restore Defaults, 5 font families, 4 weights, `14–60 pt` center-bottom-anchored scaling, RGB/opacity `ColorPicker` for primary & secondary text, 3 text edge treatments (None / Soft Shadow / Outline), Dual-line and Single-line modes, optional **Word / Line Karaoke Sweep**, and toggleable **Translation** and **Pronunciation (Romaji)** lines.
- **Smart Cursor Dodge & Per-Display Anchors**:
  - **Smart Cursor Dodge**: Automatically fades the locked click-through overlay (configurable opacity `5%–60%`) when the cursor approaches so you can read or click underneath, and restores immediately on `⌥` interaction — requires zero Accessibility permissions and installs zero monitors when idle or unlocked.
  - **Per-Display Relative Anchors & Magnetic Snap**: Saves normalized coordinates per display (`CGDisplayVendorNumber`/`Model`/`Serial`) so unplugging/replugging external monitors or switching clamshell mode restores every screen's layout without clipping. Dragging snaps magnetically within `±10pt` of horizontal screen center (hold `⌘` to bypass).
- **Interactive Mode (`Hover + Hold ⌥`) & Timing Controls**: Hover over the visible lyrics bar and hold **`⌥ Option`** to drag from any character, adjust per-track timing offset by **`±0.1s`** (hold **`⌥ + ⇧`** for **`±0.5s`** coarse steps), resize text, or control Spotify playback. Includes a **Global Audio Offset** (`-5.0s…+5.0s`) in Settings to compensate Bluetooth / AirPods latency across all tracks.
- **Menu Bar Inline Lyrics**: Optional dedicated native `NSStatusItem` (`12.5pt medium` vibrant text, removed cleanly when turned off) with configurable max width (`120–360 pt`), MacBook notch-safe width clamping (`auxiliaryTopRightArea`), and right-click context menu (Show/Hide Floating Lyrics, Lock/Unlock Click-Through, Open Full Lyrics, Settings, Quit).
- **Full Lyrics Reader (`⌃⌥⇧L` or Menu Bar)**: Dedicated scrollable window for synced and plain-text lyrics with **Follow Playback**, **click any line to seek** in Spotify, Copy Line / Copy All, and Import / Export `.lrc`.
- **Control Center Popover, Settings & First-Run Onboarding**: Bilingual **English & Simplified Chinese** (`en` / `zh-Hans`) UI, hidden-popover zero-CPU animation gating, 3-tab `NSToolbar` Settings window (**Appearance / Overlay / General**) with a 4-wallpaper live stage preview, **Launch at Login (`SMAppService`)**, full Settings window memory reclamation on close, and a one-time **First-Run Onboarding** card.

---

## Keyboard Shortcuts

### Global Shortcuts (Carbon `RegisterEventHotKey` — Zero Accessibility / Input Monitoring TCC)

Global shortcuts work from any application with 0% idle CPU and can be toggled in **Settings → General**.

| Action | Shortcut |
| :--- | :--- |
| Show / Hide Floating Lyrics | `⌃ ⌥ L` |
| Lock / Unlock Click-Through | `⌃ ⌥ K` |
| Nudge Timing Offset (`-0.1s` / `+0.1s` / Reset) | `⌃ ⌥ [` / `⌃ ⌥ ]` / `⌃ ⌥ 0` |
| Open Full Lyrics Reader | `⌃ ⌥ ⇧ L` |

### App, Overlay & Window Shortcuts

| Action | Shortcut |
| :--- | :--- |
| Temporarily Drag, Scale & Adjust Offset (`±0.1s`) | Hover over lyrics + hold `⌥ Option` |
| Coarse Timing Offset Step (`±0.5s`) | Hold `⌥ + ⇧` while clicking offset steppers |
| Bypass `±10pt` Magnetic Center Snap | Hold `⌘` while dragging overlay |
| Open Settings from Unlocked Lyrics Bar | Double-click lyrics |
| Open Settings | `⌘ ,` |
| Switch Settings Tabs (Appearance / Overlay / General) | `⌘ 1` / `⌘ 2` / `⌘ 3` |
| Increase / Decrease / Reset Font Size | `⌘ +` / `⌘ -` / `⌘ 0` |
| Close Active Lyrift Window | `⌘ W` |
| Quit Lyrift | `⌘ Q` |

---

## Architecture

```mermaid
flowchart LR
    Spotify["Spotify.app (Desktop)"] -->|"DistributedNotificationCenter<br/>.deliverImmediately PlaybackStateChanged"| Monitor["SpotifyPlaybackMonitor<br/>(CLOCK_UPTIME_RAW · Wake Resync · 1.5s/3s Adaptive Poll)"]
    Spotify <-->|"Direct Apple Events (AESendMessage)<br/>Cached PID · 3-Prop Fast Path · pPos Seek · Silent TCC"| Bridge["AppleEventSpotifyBridge"]
    Bridge <--> Monitor
    Monitor --> Model["AppModel (@MainActor)<br/>PlaybackPositionEstimator (0.1s Lead · 0.75x Slew)<br/>One-Shot Timer · NWPathMonitor · GlobalHotkeyService"]
    Model --> Lyrics["LyricsService<br/>(5s/15s Deadlines · Cross-Script Match · Local .lrc)"]
    Lyrics --> Cache["LyricsCache<br/>(64 RAM / 500 Disk LRU · 90% Batch Evict · Permanent Selections)"]
    Lyrics --> LRCLIB["LRCLIB"]
    Lyrics --> NetEase["NetEase Cloud Music<br/>(yrc · tlyric · romalrc)"]
    Lyrics --> Kugou["Kugou Music<br/>(krc XOR+zlib · language)"]
    Model --> Sync["LyricsSyncEngine<br/>(Binary Search · nextTransitionTime · Word Progress)"]
    Sync --> Panel["FloatingLyricsPanelController<br/>(NSPanel · Cursor Dodge · Per-Display Anchors)"]
    Sync --> MB["MenuBarLyricsController<br/>(Notch-Safe NSStatusItem)"]
    Sync --> Reader["FullLyricsWindowController<br/>(Scrollable · Click-to-Seek)"]
    Model --> Updater["UpdateController -> UpdateService & UpdateInstaller<br/>(Trusted HTTPS · Fail-Closed SHA-256 + Ed25519 · codesign)"]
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
4. On first run, follow the onboarding prompt to grant macOS **Automation** permission for Lyrift to communicate with Spotify.

> **Note on ad-hoc signing & macOS Automation (TCC) permissions:** Ad-hoc signatures (`CODESIGN_IDENTITY="-"`) bind macOS code-signing identity to each build's `CDHash`, which changes on every new release. Because of this, macOS may ask you to re-grant Spotify **Automation** permission after updating an ad-hoc-signed build. Signing with a persistent local certificate or an Apple `Developer ID Application` certificate via `CODESIGN_IDENTITY` keeps TCC permissions intact across updates.

### Build from Source

Requires **macOS 14.0+** and **Swift 6.0+ / Xcode**. Supports **`arm64`** (default), **`x86_64`**, and **`universal`** builds.

```bash
git clone https://github.com/JoyceMkm/Lyrift.git
cd Lyrift

# Run strict unit tests and Thread Sanitizer checks
swift test -Xswiftc -warnings-as-errors
swift test --sanitize=thread

# Build & verify app bundle -> dist/Lyrift.app
# Usage: ./scripts/build-app.sh [debug|release] [version] [arm64|x86_64|universal]
./scripts/build-app.sh release

# Build release DMG + .sha256 (+ optional notarization & .sig) -> dist/Lyrift-<version>-<arch>.dmg
# Usage: ./scripts/build-release.sh [version] [arm64|x86_64|universal]
./scripts/build-release.sh
```

### Code Signing, Notarization & Ed25519 Release Verification

- **Apple Events Entitlement (`Resources/Lyrift.entitlements`)**:
  Declares `com.apple.security.automation.apple-events` so Hardened Runtime never blocks Spotify Apple Events. `scripts/build-app.sh` verifies both `codesign --verify --deep --strict` and the presence of this entitlement on every bundle.
- **Developer ID Signing (`CODESIGN_IDENTITY`)**:
  Defaults to ad-hoc (`-`). Set `CODESIGN_IDENTITY` to a persistent local Code Signing certificate or an Apple **`Developer ID Application: ...`** certificate to enable Hardened Runtime (`--options runtime --timestamp`) and stable TCC identity across updates. Optionally set `BUILD_NUMBER` to override the auto-derived numeric `CFBundleVersion`.
- **Apple Notarization & Stapling**:
  When signing with a Developer ID certificate, `scripts/build-release.sh` automatically notarizes and staples both `Lyrift.app` and the final `.dmg` (before computing `.sha256` and `.sig`) when either of the following is set:
  - `NOTARYTOOL_KEYCHAIN_PROFILE` (profile stored via `xcrun notarytool store-credentials`), or
  - `APPLE_ID` + `APPLE_TEAM_ID` + `APPLE_APP_SPECIFIC_PASSWORD`.
- **Fail-Closed Ed25519 Update Signatures (`scripts/ed25519-tool.swift`)**:
  Generate an offline signing key pair (`0600` permissions, never overwrites existing files):
  ```bash
  swift scripts/ed25519-tool.swift generate ~/.secrets/lyrift-ed25519.key
  ```
  Pass `LYRIFT_ED25519_PRIVATE_KEY_FILE` (or `LYRIFT_ED25519_PRIVATE_KEY` — raw 32-byte binary, Base64 32-byte seed, or RFC 8410 PKCS#8 PEM) when building:
  - `scripts/build-app.sh` automatically derives the public key (or reads `LYRIFT_ED25519_PUBLIC_KEY`) and embeds it into `Info.plist` as **`LyriftUpdatePublicKey`** so installed builds verify future updates fail-closed.
  - `scripts/build-release.sh` signs the raw 32-byte SHA-256 digest of the stapled `.dmg` to emit `<dmg>.sig`.

  Full Developer ID + Notarization + Ed25519 release example:
  ```bash
  CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
  NOTARYTOOL_KEYCHAIN_PROFILE="lyrift-notary" \
  LYRIFT_ED25519_PRIVATE_KEY_FILE="$HOME/.secrets/lyrift-ed25519.key" \
    ./scripts/build-release.sh 0.5.0 arm64
  ```

### GitHub Actions CI & Release Workflows

- **CI (`.github/workflows/ci.yml`)**: Runs on `macos-15` for every push to `main` and every pull request:
  1. `swift build -Xswiftc -warnings-as-errors`
  2. `swift test -Xswiftc -warnings-as-errors`
  3. `swift test --sanitize=thread` (Thread Sanitizer)
  4. `./scripts/build-app.sh release` (verifies bundle packaging, `codesign`, and Apple Events entitlement)
- **Release (`.github/workflows/release.yml`)**: Triggered on pushing a `v*` tag (e.g. `v0.5.0`). Runs `swift test -Xswiftc -warnings-as-errors`, skips if the release already exists (`gh release view`), validates paired signing secrets (`CODESIGN_IDENTITY` with `MACOS_CERTIFICATE_P12_BASE64` + `MACOS_CERTIFICATE_PASSWORD`), imports the certificate into a temporary keychain, runs `./scripts/build-release.sh "$VERSION" arm64` with optional notarization (`APPLE_ID`, `APPLE_TEAM_ID`, `APPLE_APP_SPECIFIC_PASSWORD`) and Ed25519 signing (`LYRIFT_ED25519_PRIVATE_KEY`), removes the temporary keychain, and publishes `.dmg`, `.dmg.sha256`, and optional `.dmg.sig` to GitHub Releases.

---

## Privacy & Permissions

- **Zero telemetry or analytics**. Lyrift never collects usage data, listening history, or account credentials.
- **Automation permission (Spotify only)**: Used strictly via direct Apple Events to read playback state/position, jump playback on click-to-seek (`pPos`), and invoke optional play/pause/skip controls. Lyrift targets Spotify only when its process is already running and never launches it unexpectedly.
- **Zero Accessibility or Input Monitoring permissions**: Global shortcuts use Carbon `RegisterEventHotKey`, and Smart Cursor Dodge uses lightweight AppKit mouse-move monitors strictly while the locked overlay is visible.
- **Network requests**: Connects only to `lrclib.net`, `music.163.com`, and `lyrics.kugou.com` (via ephemeral, cache-free sessions) for lyrics lookup/search, and to trusted GitHub hosts (`api.github.com`, `github.com`, `objects.githubusercontent.com`, `release-assets.githubusercontent.com`) when checking or downloading updates from `JoyceMkm/Lyrift` (auto-check can be disabled in Settings).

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
│   ├── ci.yml                              # macOS build/test (-warnings-as-errors), TSan & release bundle check
│   └── release.yml                         # v* tag test, Developer ID sign/notarize, Ed25519 & GitHub Release
├── assets/                                 # README icon assets
├── Resources/
│   ├── AppIcon.icns                        # Compiled macOS app icon
│   ├── Info.plist                          # Bundle metadata & supported localizations (en, zh-Hans)
│   ├── Lyrift.entitlements                 # Hardened Runtime Apple Events entitlement for Spotify
│   ├── en.lproj/                           # English InfoPlist strings
│   └── zh-Hans.lproj/                      # Simplified Chinese InfoPlist strings
├── Sources/
│   ├── LyriftCore/                         # Testable core library (zero UI dependencies)
│   │   ├── BuildInfo.swift                 # Shared bundle/fallback version resolver
│   │   ├── Cache/
│   │   │   └── LyricsCache.swift           # 64 RAM / 500 Disk LRU (90% batch evict), permanent selections & offsets
│   │   ├── Localization/
│   │   │   └── L10n.swift                  # Bilingual en / zh-Hans string catalog
│   │   ├── Models/                         # AppSettings (6 presets), LyricsDocument (LyricWord/Romaji), PlaybackState, Track
│   │   ├── Parsing/
│   │   │   ├── LRCParser.swift             # Enhanced LRC (<mm:ss.xx>), HTML unescape, credit filter & .lrc serializer
│   │   │   └── KRCParser.swift             # NetEase YRC & Kugou KRC (XOR + zlib) word-sync & [language] parser
│   │   ├── Providers/                      # LyricsProvider (5s/15s arbitration, Local .lrc), LRCLIB, NetEase, Kugou
│   │   ├── Spotify/
│   │   │   ├── SpotifyBridge.swift         # AppleEventSpotifyBridge (AESendMessage, cached PID, 3-prop fast-path, pPos seek)
│   │   │   └── SpotifyPlaybackMonitor.swift # .deliverImmediately notifications, wake resync & adaptive coalesced polling
│   │   ├── Sync/
│   │   │   ├── LyricsSyncEngine.swift      # Binary-search resolver, 0.1s display lead & nextTransitionTime
│   │   │   ├── PlaybackClock.swift         # Sleep-safe CLOCK_UPTIME_RAW monotonic clock
│   │   │   └── PlaybackPositionEstimator.swift # RTT-midpoint anchor & monotonic 0.75x backward slew
│   │   └── Update/
│   │       ├── UpdateService.swift         # Trusted HTTPS GitHub Releases checker (ephemeral URLSession)
│   │       └── UpdateInstaller.swift       # Fail-closed SHA-256 + Ed25519 verifier, codesign & atomic swap
│   └── LyriftApp/                          # Native macOS menu bar app (SwiftUI + AppKit)
│       ├── LyriftApp.swift                 # MenuBarExtra entry point & local ⌘ shortcut monitor
│       ├── AppModel.swift                  # @MainActor state machine, one-shot timer, hotkeys & seek wiring
│       ├── Design/
│       │   └── LyriftDesign.swift          # Dark/Light frosted surfaces, cached CA outer shadow & animation gating
│       ├── Services/
│       │   ├── GlobalHotkeyService.swift   # Zero-TCC Carbon RegisterEventHotKey controller
│       │   ├── LaunchAtLoginService.swift  # SMAppService launch-at-login integration
│       │   ├── NetworkPathMonitor.swift    # NWPathMonitor auto-retry on network reconnect
│       │   └── UpdateController.swift      # Update lifecycle state machine & scheduling
│       ├── Views/                          # FloatingLyricsView, LyricsFormatting, MenuBarView (+ extensions), SettingsView & SettingsWindowController
│       └── Window/
│           ├── FloatingLyricsPanelController.swift # Click-through NSPanel, Smart Cursor Dodge, per-display anchors & magnetic snap
│           ├── MenuBarLyricsController.swift       # Notch-safe inline menu bar NSStatusItem
│           ├── FullLyricsWindowController.swift    # Scrollable full-song lyrics reader with click-to-seek
│           └── OnboardingWindowController.swift    # One-time first-run welcome & permission setup card
├── Tests/
│   ├── LyriftCoreTests/                    # Core unit tests (parsers, sync, clock/estimator, providers, cache, Spotify, updater)
│   └── LyriftAppTests/                     # AppModel, Option gate, per-display anchors, hotkeys, menu bar lyrics & L10n tests
└── scripts/
    ├── build-app.sh                        # Builds, version-syncs, embeds LyriftUpdatePublicKey & signs/verifies dist/Lyrift.app
    ├── build-release.sh                    # Optional notarization/stapling + packages .dmg, .sha256 & optional .sig
    └── ed25519-tool.swift                  # CryptoKit Ed25519 key generator (0600), public-key extractor & DMG signer
```

## License

Released under the [MIT License](LICENSE).
