<img src="icon.svg" width="128" alt="AAADock">

# AAADock

English | [Tiếng Việt](README.vi.md)

An open-source dock for macOS, written in Swift. Music, search, system status and your running AI agents open as cards that grow right out of the dock.

## Features

- 9 background styles (glass, gradient, album art, your own image...), 3 dock shapes, and saved themes.
- Music tile with a live waveform and a playback card.
- App and file search.
- Battery, Wi-Fi, volume, CPU and RAM.
- A count of the Claude Code, Codex and Cursor agents currently working.
- Notification badges, drag to reorder and pin, auto-hide, multiple displays, and a dock that stays visible over Launchpad.
- English and Vietnamese interface. Change it in **Settings → System**.

## Install

Requires macOS 13 or later. So far it has only been tested on macOS 15 with Apple Silicon.

1. Download the zip from [Releases](https://github.com/huy97/AAADock/releases), unzip it, and drag `AAADock.app` into Applications.
2. The app isn't notarized by Apple, so macOS blocks it the first time. Open **System Settings → Privacy & Security**, scroll down and choose **Open Anyway**.
3. Grant permissions when asked:
   - **Accessibility**: shows notification badges and keeps windows from being covered by the dock.
   - **Screen & System Audio Recording**: draws the music waveform. Without it, only the waveform is missing.

Right-click the dock and choose **AAADock Settings...** to change the look or hide the macOS Dock. Before uninstalling, turn off **Hide the macOS Dock**.

## Build from source

```bash
./build.sh                 # build and open
./build.sh release 0.1.0   # create dist/AAADock-0.1.0.zip
```

Requires the Xcode Command Line Tools (`xcode-select --install`).

## Privacy

Everything runs on your Mac and the app sends no data anywhere. Audio is analyzed in memory only, to draw the waveform. Agent session files are read only to tell when work starts and ends. Chat content is never shown or stored.

## License

[MIT](LICENSE)
