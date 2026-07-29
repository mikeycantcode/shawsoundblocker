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

### API key

`build.sh` bakes an OpenRouter key into the binary so the shipped app needs no setup.
It looks for the key in this order:

1. `$OPENROUTER_API_KEY`
2. `security find-generic-password -w -s openrouter -a openrouter` (your login keychain)

If neither is found the build still succeeds and prints a warning — the app ships
without a key and ad classification stays off.

The key is XOR-obfuscated into the gitignored `Sources/ShawSoundBlocker/SecretsGenerated.swift`.
**This is obfuscation, not security.** Anyone with the `.app` can recover the key; always
use a spend-limited key.

### Clearing downloaded models

```sh
./build.sh --clean-models
```

Or delete the directory by hand:

```
~/Library/Application Support/ShawSoundBlocker/Models
```

## Install

Open the DMG and drag the app to Applications.

## Layout

| Path | Purpose |
| --- | --- |
| `Sources/ShawSoundBlocker/AppDelegate.swift` | Status item + popover lifecycle |
| `Sources/ShawSoundBlocker/PopoverView.swift` | SwiftUI popover UI |
| `Sources/ShawSoundBlocker/TranscriptView.swift` | Live transcript lines under the chart |
| `Sources/ShawSoundBlocker/Secrets.swift` | Deobfuscates the embedded API key |
| `Sources/ShawSoundBlocker/Settings.swift` | UserDefaults-backed settings |
| `Resources/Info.plist` | Bundle metadata (`LSUIElement` — no Dock icon) |

## Status

Full pipeline is wired: system audio tap → Apple SpeechAnalyzer transcription →
sliding window → local prefilter → OpenRouter classifier → mute/restore. See SPEC.md.

Requires macOS 26 and System Audio Recording permission on first launch.
