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

Releases from CI are signed with a Developer ID certificate and notarized by Apple,
so they open with a normal double-click. Local builds fall back to ad-hoc signing when
no Developer ID identity is present — those still need right-click → Open.

### API key

`build.sh` bakes an OpenRouter key into the binary so the shipped app needs no setup.
It looks for the key in this order:

1. `$OPENROUTER_API_KEY`
2. `security find-generic-password -w -s openrouter -a openrouter` (your login keychain)

In CI it comes from the `OPENROUTER_API_KEY` repo secret. The workflow fails the build
if a key-shaped string ends up greppable in the binary.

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

## Signing

Release builds need these repo secrets:

| Secret | Source |
| --- | --- |
| `MACOS_CERT_P12_BASE64` | Developer ID Application cert + key, exported as `.p12`, base64'd |
| `MACOS_CERT_PASSWORD` | Password used on that `.p12` |
| `NOTARY_KEY_P8_BASE64` | App Store Connect API key (`.p8`), base64'd |
| `NOTARY_KEY_ID` / `NOTARY_ISSUER_ID` | Shown on the App Store Connect Keys page |

The private key and `.p8` live outside this repo in `~/.shawsoundblocker-signing/`.
Neither is recoverable from Apple if lost — back that folder up.
