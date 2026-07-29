# Shaw Sound Blocker

A tiny macOS menu bar app. Shows an **S** in the status bar next to Wi-Fi; clicking it
opens a pillbox popover with a single **Automute** toggle.

## Build

```sh
./build.sh
```

Produces a universal (arm64 + x86_64) app bundle and a distributable disk image:

- `build/Shaw Sound Blocker.app`
- `build/ShawSoundBlocker.dmg`

The app is ad-hoc signed. On first launch, right-click → Open to get past Gatekeeper.

## Install

Open the DMG and drag the app to Applications.

## Layout

| Path | Purpose |
| --- | --- |
| `Sources/ShawSoundBlocker/AppDelegate.swift` | Status item + popover lifecycle |
| `Sources/ShawSoundBlocker/PopoverView.swift` | SwiftUI popover UI |
| `Sources/ShawSoundBlocker/Settings.swift` | UserDefaults-backed settings |
| `Resources/Info.plist` | Bundle metadata (`LSUIElement` — no Dock icon) |

## Status

The Automute setting persists across launches. The muting behavior itself is not wired
up yet — this is the shell and the toggle.
