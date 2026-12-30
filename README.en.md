<p align="center">
  <img src="docs/images/icon.png" width="128" alt="GrindIsland icon">
</p>

<h1 align="center">GrindIsland</h1>

<p align="center">
  Turns the MacBook notch into a dynamic island: synced lyrics while music plays,<br>
  notices for volume, power and headphones, and tools when you open it.
</p>

<p align="center">
  <a href="https://github.com/liaw-boy/GrindIsland/releases/latest"><b>Download</b></a> ·
  <a href="#install">Install</a> ·
  <a href="#features">Features</a> ·
  <a href="#updates-and-going-back">Updates and going back</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="README.md">繁體中文</a>
</p>

<p align="center">
  <img src="docs/images/lyrics.png" width="640" alt="The open lyrics page: cover and playback controls on the left, synced lyrics with a translation on the right"><br>
  <sub>The open lyrics page. The song, cover and lyrics are made up.</sub>
</p>

Requires macOS 14 or later on Apple silicon. It also works on screens without a notch. The interface is in English and Traditional Chinese.

## Install

1. Download `GrindIsland-<version>.zip` from [Releases](https://github.com/liaw-boy/GrindIsland/releases/latest), unzip it and drag `GrindIsland.app` into Applications.
2. macOS blocks the first launch because the app is not notarized by Apple.
   - **macOS 15 or later**: press Done, then go to System Settings › Privacy & Security and press Open Anyway near the bottom.
   - **macOS 14**: right-click the app, choose Open, then press Open again.

## How to use

- Rest the pointer on the notch, or click it, to open the island. You can turn off opening by hover in Settings.
- The open island has seven pages: lyrics, timers, controls, AI quota, calendar, shelf and system. `⌥1` to `⌥7` switch pages and `Esc` closes the island.
- Drag a file onto the notch to open the shelf.
- Turn off the pages and notices you do not need in Settings.

## Features

| Feature | What it does |
|---|---|
| **Synced lyrics** | Apple Music and Spotify, with translations where available, and playback controls |
| **Mac notices** | Volume, brightness, charging and low battery, headphones, lost network, microphone and camera in use |
| **Timers** | Focus timer, countdown (up to 24 hours) and stopwatch, which can run at the same time |
| **Calendar and reminders** | Today's events, and a notice before a meeting starts |
| **Shelf** | Park files on the island; see recent screenshots and copied text |
| **Screenshots and recording** | Screenshots, copying text out of a picture, screen recording |
| **System** | CPU, memory, network and battery |
| **AI quota** | How much of your AI tool quota is left. Needs [UsageView](https://github.com/liaw-boy/UsageView) |

## Permissions

macOS asks for a permission when you first use the feature that needs it. If you refuse, only that feature stops working.

| Permission | Used for |
|---|---|
| Control Music or Spotify | Reading the current song, playback controls |
| Calendars, Reminders | Showing events and reminders |
| Screen and system audio recording, microphone | Screen recording |
| Accessibility | Replacing the system volume and brightness display |

## Privacy

The app itself goes online for the first three things below. The fourth happens only when you ask for it. Everything else stays on your Mac.

- **Lyrics**: sends the title and artist to NetEase Cloud Music or LRCLIB.
- **Spotify covers**: downloaded from Spotify's image server while Spotify plays.
- **Update check**: asks GitHub once a day. You can turn it off.
- **Taildrop**: if the Tailscale command line tool is installed, the shelf can send files to a device you pick. They travel through Tailscale.

The Privacy page in Settings lists what is stored on your Mac and lets you clear it.

## Updates and going back

- **Update**: the app checks once a day, or use Settings › About to check now. The signature is verified before an update is installed.
- **What changed**: see the notes of each version on [Releases](https://github.com/liaw-boy/GrindIsland/releases).
- **Go back**: quit the app, download the older `GrindIsland-<version>.zip` from Releases and replace the app in Applications. To stay there, turn off the automatic check in Settings.

## Known limits

- Music support covers Apple Music and Spotify only.
- Lyrics come from online libraries, so some songs have none. If the timing is off, you can adjust it for each song.
- Recording the microphone with the screen needs macOS 15 or later.
- The AI quota page is empty without UsageView.
- Sound and picture staying in step has not been tested for recordings longer than 5 minutes.

## Development

```sh
swift test                 # unit tests
scripts/build-app.sh       # makes GrindIsland.app
```

Questions and suggestions are welcome in [Issues](https://github.com/liaw-boy/GrindIsland/issues).

## Licence

[MIT](LICENSE)
