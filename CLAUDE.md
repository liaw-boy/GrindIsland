# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

GrindIsland is a macOS 14+ "accessory" (`LSUIElement`, status-bar item only) Swift/SwiftUI app that draws a "dynamic island" over the MacBook notch. It shows synced lyrics for Apple Music and Spotify. The UI is Traditional Chinese or English (設定 › 一般 › 語言, default: follow the system).

Besides lyrics it has Mac notices (volume, brightness, charging, AirPods) and pages for timers (focus timer, countdown, stopwatch), controls, calendar/reminders, a file shelf, screenshots, screen recording and system stats; every feature can be turned off. The AI-agent feature (cat cards, permission approval hook, usage statistics) was removed on 2026-12-02 at the user's request; do not bring it back. Later that day the user asked for one piece back: Claude's 5-hour / 7-day limits on the 系統 page (`ClaudeQuota`), read only from the file UsageView's status-line bridge writes (`~/.claude/usageview-rate-limits.json`); never read Claude credentials or call the usage API. On 2026-12-03 it moved to its own 額度 page (tab 7), which also shows every AI UsageView tracks plus local spend, read from UsageView's cache `~/Library/Caches/QuotaBar/snapshots.json` (`AIUsage`: limits with a run-out estimate, a 用量 side with daily spend and this week's models); only AIs UsageView tracks (its `trackedProviders` preference). Same rule: files only, no credentials, no network; never show its per-project names.

Git repo (GitHub `liaw-boy/GrindIsland`, public, MIT); CI (`.github/workflows/ci.yml`) runs `swift test` on macos-latest. XCTest suite in `Tests/GrindIslandTests` for the pure logic; no linter. Reference app for sizes and behavior: see the auto-memory note on 靈動歌詞 (sizes and motion were measured from it; do not copy its code or assets).

## Commands

```sh
swift build                      # debug build -> .build/debug/GrindIsland
swift build -c release
swift test                       # run after every code change; must pass before reporting done
swift test --filter ParseLRCTests                 # one test class
swift test --filter ParseLRCTests/testSomething   # one test method
```

Tests cover pure logic only (one `*Tests.swift` per unit: lyrics, cache, calendar rules, battery, clipboard, shelf…). Use made-up data and temp directories; never the real `~/Library/Application Support/GrindIsland`. UI, animation and click behavior still need a real run.

`GrindIsland.app/` is built by `scripts/build-app.sh` (release binary + `Support/Info.plist` + Sparkle.framework), Apple silicon only, signed with the self-signed "GrindIsland Release Signing" identity in the login keychain (falls back to ad-hoc without it); a stable identity keeps macOS permissions across updates. It is not in git. No notification sounds (the user does not want any). To update it: back up the old bundle, run `scripts/build-app.sh`, then `open` it. Edit `Support/Info.plist`, never the bundle's copy. Keep `NSAppleEventsUsageDescription` (Music and Spotify via AppleScript) and the calendar/reminders usage strings.

**Updates (Sparkle):** the app checks `SUFeedURL` (appcast on the GitHub Releases of `liaw-boy/GrindIsland`) daily; downloads must match `SUPublicEDKey`. The EdDSA private key lives only in the login keychain (account `GrindIsland`); never export it into the repo. `scripts/release.sh <version> <build>` prepares `dist/` (zip + signed appcast) and prints the `gh release create` command; tagging and publishing need the user's go-ahead.

**Two preference domains:** the `.app` uses `com.boywei.GrindIsland`; the bare debug/release executable uses `GrindIsland`. Tests via `.build/debug/GrindIsland` never touch the user's real settings; do not edit the `.app` domain.

Launch/env switches for verification (screenshots, recordings): `--expanded` (start expanded, auto-collapse off), `--tab=N` (0 lyrics, 2 timers, 3 calendar, 4 shelf, 5 system, 6 controls, 7 AI quota), `--open-at-launch` (expand with the pointer away), `--simulate-idle` (do not start the music tracker), `--simulate-no-notch`, `--draw-notch` (screenshots do not capture the hardware notch: draws a stand-in so you can judge how the island joins it), `--settings`, `--test-gear`, `--test-menu` (open/close our own status menu), `--test-idle-at=N` / `--test-active-at=N` (pretend playback stopped / resumed); more `--test-*` switches fake a notice or page state (volume, brightness, charge, headphones, shelf, timer, record…; grep `"--test-` for the list). `--test-*` and `--simulate-*` exist only in debug builds (`LaunchArgs`, decided at compile time): otherwise any process could start the release binary, or a link to it, with `--test-record=` and borrow its Screen Recording permission. Check with `.build/debug/GrindIsland`. Read arguments through `LaunchArgs.all`, never `CommandLine.arguments`.

## Architecture

Entry: `App/main.swift` → `AppDelegate` (status-bar menu, starts `MusicTracker` and the Mac monitors, purges the lyric cache, shows `NotchPanel`).

- **Notch/**
  - `NotchPanel`: one borderless non-activating `NSPanel`, sized to the expanded island plus a 48×24 overshoot margin and `NotchGeometry.windowExtraTop`, centered at the top of the target screen. `hitTest` returns nil outside what is drawn, so clicks pass through to the menu bar; it reads `NotchGeometry` sizes, so any island size change must be mirrored there. Also: global/local mouse monitors (pointer proximity, outside-click collapse), auto-collapse watcher (pointer left → 0.35s; never entered → 2.5s), fullscreen-app hiding, screen-change handling.
  - Island style (setting 外觀): `notch` (wings beside the notch, lyric hanging below), `capsule` (floating), `attached` (fused: the notch layout in a fully rounded capsule: the island starts at the screen's top edge (its top corners are rounded too) and wraps the notch, collapsed 330 wide with 55pt wings, expanded 584×178 with 12pt lower corners = `NotchGeometry.notchCorner`; idle it hides inside the notch). `auto` = attached with a usable notch, capsule otherwise. Layout flags: `notchStyle`, `attached`, and `integrated` (= either; use it for wings / top-bar layout); never branch on `hasNotch` for layout. Expanded content is 540pt wide in every style (`contentEdge`, `topBarHeight`); keep margins symmetric.
  - **Several displays:** "顯示在 › 所有螢幕" (`AppSettings.allScreens`) gives every display its own `NotchPanel` + `NotchGeometry` (`NotchPanel.syncExtraPanels()`); views get their island's geometry from `@EnvironmentObject`, never `NotchGeometry.shared` (that is only the main island). Content (music, notices) is shared; expanding is per display.
  - `NotchGeometry`: sizes, notch measurement (`safeAreaInsets` / `auxiliaryTop*Area`; virtual notch on displays without one), `pointerNear`, idle silhouette constants.
  - `IslandPresence`: decides whether the island exists at all (music *playing* — paused counts as not playing, 4s grace — or a notice, running timer, upcoming meeting or recording). Features add their source here.
  - `NotchRootView`: root view. Animations (`.animation` for expand and `pointerNear`) live on the **root**, outside the centering frame, so size and position animate together; putting them inside makes one edge jump first. The tap/click area is the island as drawn, not the fixed-size content.
  - `CommonModeTimer`: use `Timer.commonModeTimer` for every timer; default-mode timers stop while a menu is open.
- **Music/**
  - `MusicTracker`: polls Music (and Spotify, only while it runs) via `NSAppleScript` every 0.5s (every 2s while nothing plays and the island is collapsed: `shouldPoll`) plus their playback notifications; `choose` follows the playing player (ties keep `source`), and every control goes to `source`. Never compile the Spotify script unless Spotify is running: without Spotify installed, compiling it makes macOS ask where Spotify is. Spotify gives duration in ms, repeat on/off only, no favourite, and artwork as a URL (downloaded from Spotify's CDN only, `allowedArtworkURL`). Read position only through `livePosition()`.
  - `LyricService`: sources NetEase (POST search; the old GET search is rate limited) → LRCLIB exact → LRCLIB fuzzy search by duration; chain order depends on CJK. Stores raw LRC (`LyricPayload`), parses with `parseLRC` (filters credit lines). `currentLyrics` (as sung, expanded view) and `compactLyrics` (long lines split by `LyricSplitter`) are separate.
  - `LyricCache`: `~/Library/Application Support/GrindIsland/lyrics`, file name = SHA256 of the track key, file mtime = last played, 14-day retention, 800 max. No per-song disk writes while playing.
  - `FlowingKaraokeView` (sweep + marquee), `NowPlayingView` (expanded page), `ChineseConverter` (Simplified→Taiwan Traditional for translations).
- **Languages:** the Chinese text in the code is the lookup key; its English is in `Support/en.lproj/Localizable.strings` (`LocalizationTests` fails on a literal without one). Use `LocalizedStringKey` or `String(localized:)`, never translate text that is compared or parsed. `AppLanguage` keeps the choice in the app's own `AppleLanguages`, applied at launch. Permission prompts: English in `Info.plist`, Chinese in `zh-Hant.lproj/InfoPlist.strings`. Only the packaged `.app` has the tables: the bare debug executable is always Chinese. English is longer: check a screenshot.
- **Settings/**: `AppSettings` (UserDefaults) and `SettingsView`. Keep it small; behavior that nobody needs to choose is fixed, not a setting.

## Pitfalls learned the hard way

- SwiftUI does not hit-test transparent areas: give every custom button `.contentShape(Rectangle())`.
- Measure with a real recording or screenshots, not reasoning; and make sure the island is not being clicked by the user during a test (it expands/changes tabs and ruins the data).
- If the "reference app" is running, its island overlaps ours at the same place and corrupts measurements.
- Screenshots do not capture the physical notch as black; our idle silhouette shows in screenshots but is hidden behind the real notch.

## Key design decisions (ClaudeVault/GrindIsland/decisions.md)

- Never animate the NSWindow frame; the window is fixed-size and SwiftUI does the motion.

Project memory (progress / decisions / log) lives in `../ClaudeVault/GrindIsland/` (outside this repo).
