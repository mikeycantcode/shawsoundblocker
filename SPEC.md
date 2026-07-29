# Shaw Sound Blocker — Ad Muting Spec

Status: draft, not implemented. Current app ships the menu bar shell, the CoreAudio
tap, and the dither chart.

## Goal

While Automute is on: continuously transcribe system audio on-device, classify short
rolling windows of that transcript with a cheap remote model, and mute output for the
duration of an ad — restoring the previous volume when the ad ends.

## Pipeline

```
CoreAudio global tap (already built)
    │  Float32 PCM, device sample rate
    ▼
Resampler ──► 16 kHz mono AVAudioPCMBuffer
    │
    ├──► SpectrumAnalyzer ──► DitherChart        (already built)
    │
    ▼
SpeechTranscriber (on-device, Apple SpeechAnalyzer)
    │  volatile + finalized text, streaming
    ▼
TranscriptWindow — rolling ~20 s of finalized text
    │
    ├──► LocalPrefilter   (regex/keyword fast path, 0 ms, 0 cost)
    │
    ▼  (debounced: only on ≥N new words, min 3 s between calls)
OpenRouter classifier ──► {isAd: bool, confidence: 0..1, reason: string}
    │
    ▼
AdStateMachine (hysteresis) ──► MuteController
```

## 1. Speech-to-text: Apple SpeechAnalyzer / SpeechTranscriber

**Chosen.** Built into macOS 26 — the deployment target we already require for
CoreAudio process taps. Zero dependencies, zero model download, no bundle bloat,
no license question, and Apple reports it running several times faster than
Whisper Small on Apple silicon. Fully on-device.

```swift
let transcriber = SpeechTranscriber(
    locale: .current,
    transcriptionOptions: [],
    reportingOptions: [.volatileResults],
    attributeOptions: [])
let analyzer = SpeechAnalyzer(modules: [transcriber])
// feed AnalyzerInput(buffer:) from the tap's IO block via an AsyncStream
```

Notes:
- `AssetInventory.assetInstallationRequest(supporting:)` must run once to pull the
  locale asset; surface progress in the panel on first launch.
- Use **finalized** results for classification; volatile results are for display only.
- Ads are music-heavy and often overlap speech — expect noisy transcripts. The
  classifier prompt must tolerate garbage.

### Alternatives considered

| Option | Verdict |
| --- | --- |
| **Parakeet v3 via FluidAudio** (Swift, runs on the Neural Engine) | Strongest third-party pick — fast, 25 languages. Adds a SPM dependency and a ~600 MB model download. Use this only if we ever need to support macOS 14–15, which taps already rule out. |
| **whisper.cpp** | Most portable, widest language coverage, but slower than both above on Apple silicon and needs GGML model management. No advantage here. |
| **Moonshine** | Tiny and fast for short clips, weaker on long streaming audio. |

## 2. Classifier: OpenRouter

### The free-tier problem

OpenRouter caps `:free` model IDs at **20 requests/minute and 50 requests/day**
(1,000/day once $10 of credits has ever been purchased). A 5-second poll is
720 requests/hour. Free tier gives roughly **4 minutes of protected listening per
day**; even the $10 tier gives about 1.4 hours. Free models are also volatile —
seven free endpoints were delisted in a single ten-day window this month.

**Free is not viable for the always-on loop.** It is fine for development.

### Recommended model

**`google/gemini-3.5-flash-lite`** — $0.30/M input, $2.50/M output, no platform
request cap on paid variants.

Cost at a realistic cadence (~600 input tokens per call, ~15 output, one call every
5 s while audio is playing):

| Listening | Calls | Cost |
| --- | --- | --- |
| 1 hour | 720 | ~$0.14 |
| 4 hours/day, 30 days | 86,400 | ~$16/month |

With the local prefilter and change-debouncing below, expect **60–80% fewer calls** —
call the model only when the transcript actually moved and the prefilter is uncertain.
Realistic target: **under $5/month** for heavy use.

Free options for development: `inclusionai/ling-3.0-flash:free`,
`poolside/laguna-xs-2.1:free`. Keep the model ID in Settings so it can be swapped
without a rebuild — free IDs churn.

### Request shape

```
POST https://openrouter.ai/api/v1/chat/completions
model: <settings.classifierModel>
max_tokens: 40
temperature: 0
response_format: json_schema { isAd: boolean, confidence: number, reason: string }
```

System prompt, roughly:

> You classify short transcript windows from live audio. Decide whether the CURRENT
> moment is an advertisement (product pitch, sponsor read, promo, station ID) rather
> than program content. Transcripts are noisy and may be fragmentary. Answer only with
> the JSON schema. If uncertain, isAd=false.

The API key lives in the **macOS Keychain**, entered via the panel. Never in
UserDefaults, never in the repo.

## 3. Local prefilter (free, instant)

Runs before every remote call:

- **Strong ad signals** → mute immediately, don't wait for the round trip:
  "this episode is brought to you by", "use code", "promo code", "visit
  <domain>.com/<slug>", "terms and conditions apply", "limited time offer",
  "call now".
- **Strong content signals** → skip the remote call entirely.
- Everything else → remote call.

This is what makes the cost table above conservative, and it cuts mute latency for
the most common ad openers to near zero.

## 4. Ad state machine

States: `content → suspectedAd → muted → suspectedEnd → content`

- Enter `muted` on: prefilter strong hit, **or** two consecutive `isAd=true` with
  confidence ≥ 0.7.
- Leave `muted` on: two consecutive `isAd=false`, **or** a 3-minute hard ceiling
  (fail open — never leave the user silently muted).
- Minimum mute duration 5 s to avoid flapping on a mid-ad pause.
- While muted, **keep transcribing**. The tap captures each process's stream before
  device output volume is applied, so muting does not blind us. This is what makes
  automatic unmuting possible.

## 5. Mute controller

**v1:** system output volume via CoreAudio
(`kAudioDevicePropertyVolumeScalar` / `kAudioDevicePropertyMute` on the default
output device). Store the prior scalar, set 0, restore exactly on exit. Persist the
stored value to disk so a crash mid-ad can't strand the user at zero — restore on
next launch.

**v2:** per-process muting. `CATapDescription(monoMixdownOfProcesses:)` with
`muteBehavior = .mutedWhenTapped` mutes only the tapped process. Combined with the
process object list we already read, this mutes *just the app running the ad* and
leaves everything else audible. Strictly better; more moving parts.

If the user changes the volume manually while muted, abandon the stored value and
treat their setting as the new baseline.

## 6. UI additions to the panel

- Ad state pill above the chart: `Listening` / `Ad — muted` with a mute countdown.
- Last classification reason, one line, secondary text (why it muted — trust matters).
- Chart tints red while muted.
- Settings: API key field, model picker, sensitivity (maps to the confidence
  threshold), "mute whole system / just the playing app".

## 7. Privacy

Transcript text — not audio — leaves the machine, only while Automute is on, only
in ~20-second windows, only to OpenRouter. This must be stated plainly in the UI, not
buried. Add a "never send, prefilter only" mode for users who want zero egress.

## 8. Open risks

1. **Latency.** Transcription lag + debounce + round trip means 2–5 s of ad audio
   plays before muting. The prefilter helps; nothing eliminates it. Ad *end* detection
   is worse, since silence produces no transcript — consider using the spectrum data
   we already compute to detect the content/ad boundary as a secondary signal.
2. **Music-only ads** produce no transcript at all and will not be caught.
3. **TCC permission** for system audio recording is required and is a hard gate.
4. **Ad-free podcasts read live by the host** are the hardest case — the classifier
   sees a host talking normally. This is exactly what the confidence threshold and
   sensitivity setting are for.
5. **Model ID churn** on OpenRouter. Fail soft: if the configured model 404s, fall
   back to prefilter-only and say so in the panel.
