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
TranscriptionEngine (Parakeet TDT v3 on the ANE, default)
    │  volatile + finalized text, streaming
    ├──► TranscriptView  (live text under the chart)
    ▼
SlidingWindow — rolling ~20 s / ~120 words of finalized text
    │
    ├──► LocalPrefilter   (regex/keyword fast path, 0 ms, 0 cost)
    │
    ▼  (debounced: only on ≥N new words, min 3 s between calls)
OpenRouter classifier ──► {isAd: bool, confidence: 0..1, reason: string}
    │
    ▼
AdStateMachine (hysteresis) ──► MuteController
```

## 1. Speech-to-text engine

Two engines behind one `TranscriptionEngine` protocol, chosen in Settings. Anything
downloaded is fully removable (see §1.3).

```swift
protocol TranscriptionEngine: AnyObject {
    var isReady: Bool { get }
    func start(sampleRate: Double) async throws
    func feed(_ buffer: AVAudioPCMBuffer)
    var results: AsyncStream<TranscriptChunk> { get }   // .volatile or .final
    func stop()
}
```

### 1.1 Parakeet TDT 0.6B v3 via FluidAudio — default

**Recommended.** On the Hugging Face Open ASR Leaderboard it averages **6.34% WER**
across the eight English benchmarks — better than Whisper large-v3-turbo — from a
0.6B model, and transcribes thousands of times faster than real time. FluidAudio is a
pure-Swift SPM package that runs it as CoreML **on the Apple Neural Engine**, so it
costs almost no CPU and barely touches battery while running continuously in the
background. v3 covers 25 languages. This is the right default for an always-on
menu bar app.

```swift
.package(url: "https://github.com/FluidInference/FluidAudio", from: "0.5.0")
```

### 1.2 Whisper large-v3-turbo via whisper.cpp — alternate

Offered as a second engine for the 99-language coverage and because it is the most
battle-tested option. It is slower on Apple silicon and runs on GPU/CPU rather than
the ANE, so it is the wrong default for continuous listening — but it is the right
answer for anyone whose language Parakeet v3 does not cover.

**On the two models you named:** both are good and both are 2024-era, no longer the
frontier. Whisper **large-v3-turbo** is still the most-deployed multilingual model
and a completely reasonable pick — it is just beaten on English accuracy, size, and
speed by Parakeet v3. **Distil-Whisper large-v3.5** keeps ~99% of large-v3 quality at
~6× the speed but is **English-only**, which buys you nothing over Parakeet here — it
is strictly dominated for this use case. So: large-v3-turbo as the alternate engine,
Distil-Whisper not worth shipping.

### 1.3 Model manager

A `ModelManager` owning everything on disk, with UI in the panel.

- **Location:** `~/Library/Application Support/ShawSoundBlocker/Models/<engine>/`.
  Never inside the app bundle — the DMG stays small and the models survive updates.
- **Download:** `URLSession` background download with resume data, so a dropped
  connection doesn't restart a multi-gigabyte pull. SHA-256 verified against a
  manifest before the model is marked ready.
- **Loader UI:** the panel shows a determinate progress bar with
  `downloaded / total` and transfer rate while fetching, then "Loading model…"
  during the CoreML/GGML load, then the normal chart. Automute is disabled and
  greyed with an explanation until a model is ready.
- **Sizes** (approximate, confirm against the manifest at download time):
  Parakeet TDT 0.6B v3 CoreML ≈ 1.5–2.5 GB · Whisper large-v3-turbo GGUF q5 ≈ 0.6 GB,
  fp16 ≈ 1.6 GB.
- **Uninstall:** Settings → Models lists every installed model with its on-disk size
  and a Remove button; plus a "Remove all downloaded models" action that empties the
  directory. `./build.sh --clean-models` does the same from the CLI, and the README
  documents the single path to delete by hand. **No orphaned gigabytes, ever** — this
  is the price of admission for downloading models at all.
- Deleting the model currently in use stops the engine and returns the panel to the
  download state rather than crashing.

### 1.4 Apple SpeechAnalyzer — considered, not chosen

macOS 26 ships `SpeechAnalyzer`/`SpeechTranscriber` on-device with zero download.
It is the lowest-friction option and worth keeping as a third engine, but it is a
black box: no WER numbers we can compare, no control over the model, and the locale
asset system is its own download flow anyway. Parakeet gives measurably better
accuracy for a download the user has already agreed to.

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

## 6. Sliding window

The classifier never sees a growing transcript — it sees a fixed-size window, which
is what keeps token cost flat regardless of how long the app runs.

- Keep finalized text in a deque of `(timestamp, words)`.
- Window = last **20 seconds** or **120 words**, whichever is smaller.
- Advance by ~5 s, so consecutive calls overlap by ~75%. The overlap is what lets the
  model see an ad boundary rather than a fragment.
- Skip the call entirely if fewer than **8 new words** have arrived since the last one
  — silence and music produce no new words, and therefore no spend.
- Hard cap the serialized window at 600 tokens; truncate from the front.

At 600 input tokens per call this is a fixed ~$0.0002 per call whatever model you pick.

## 7. UI additions to the panel

- **Live transcript under the dither chart** — 3 lines, ~11pt, monospaced digits off,
  secondary colour. Finalized text at full opacity, the volatile tail at ~50% so you
  can see it being revised in place. Auto-scrolls, newest at the bottom, selectable
  for copy. Empty state: "Listening…".
- Ad state pill above the chart: `Listening` / `Ad — muted` with a mute countdown.
- Last classification reason, one line, secondary text (why it muted — trust matters).
- Chart tints red while muted; the transcript line that triggered the mute stays
  highlighted.
- Model row: engine name + "Ready" / progress bar / "Download (1.8 GB)".
- Settings: API key field, model picker, sensitivity (maps to the confidence
  threshold), "mute whole system / just the playing app", Models list with sizes and
  Remove buttons.

Panel grows to roughly 300 × 300 when the transcript is shown; the transcript is
collapsible back to the compact 230-wide layout.

## 8. Privacy

Transcript text — not audio — leaves the machine, only while Automute is on, only
in ~20-second windows, only to OpenRouter. This must be stated plainly in the UI, not
buried. Add a "never send, prefilter only" mode for users who want zero egress.

## 9. Open risks

1. **Latency.** Transcription lag + debounce + round trip means 2–5 s of ad audio
   plays before muting. The prefilter helps; nothing eliminates it. Ad *end* detection
   is worse, since silence produces no transcript — consider using the spectrum data
   we already compute to detect the content/ad boundary as a secondary signal.
2. **Music-only ads** produce no transcript at all and will not be caught.
3. **TCC permission** for system audio recording is required and is a hard gate.
   The model download is a second gate — the app is inert until both clear, so the
   first-run sequence has to be sequenced and explained, not dumped on the user at once.
4. **Ad-free podcasts read live by the host** are the hardest case — the classifier
   sees a host talking normally. This is exactly what the confidence threshold and
   sensitivity setting are for.
5. **Model ID churn** on OpenRouter. Fail soft: if the configured model 404s, fall
   back to prefilter-only and say so in the panel.
