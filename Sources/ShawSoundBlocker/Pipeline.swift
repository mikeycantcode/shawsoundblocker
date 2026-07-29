import AVFoundation
import Combine
import Foundation
import os

/// Owns the whole tap → transcribe → classify → mute chain and the transcript text
/// the panel renders. AppDelegate holds one of these and nothing else.
@MainActor
final class Pipeline: ObservableObject {
    static let log = Logger(subsystem: "com.shaw.shawsoundblocker", category: "pipeline")

    /// Word-level tokens so the view can fade by recency and mark the slice that
    /// actually gets sent to the classifier.
    @Published private(set) var tokens: [TranscriptToken] = []
    @Published private(set) var windowWordCount = 0

    let monitor = AudioMonitor()
    let modelManager = ModelManager.shared
    let muteController = MuteController()
    private(set) lazy var adController = AdController(mute: muteController)

    private let classifier = AdClassifier()
    private var window = SlidingWindow()
    private var engine: TranscriptionEngine?
    private var tick: Timer?
    private var started = false
    private var lastFinalAt = Date.distantPast
    private var wasMuted = false
    /// Consecutive non-ad verdicts. Content is the overwhelming majority of any feed,
    /// so polling it at full rate is almost all wasted spend.
    private var calmStreak = 0
    private var lastClassifyAt = Date.distantPast
    private var finalWords: [String] = []
    private var nextTokenID = 0

    /// Starts everything. Safe to call repeatedly; only the first call does work.
    func start() {
        guard !started else { return }
        started = true

        monitor.start()

        let engine = modelManager.makeEngine()
        self.engine = engine

        engine.onChunk = { [weak self] chunk in
            self?.absorb(chunk)
        }
        if let speech = engine as? SpeechAnalyzerEngine {
            speech.onPrepareProgress = { [weak self] fraction, label in
                self?.modelManager.update(fraction >= 1 ? .ready : .downloading(progress: fraction))
                if fraction < 1 { self?.modelManager.update(.preparing(label)) }
            }
        }

        Task { await bringUpEngine(engine) }

        tick = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.evaluate() }
        }
    }

    func stop() {
        guard started else { return }
        started = false
        tick?.invalidate()
        tick = nil
        engine?.stop()
        engine = nil
        monitor.onPCM = nil
        monitor.stop()
        window.reset()
        finalWords = []
        tokens = []
    }

    private func bringUpEngine(_ engine: TranscriptionEngine) async {
        Self.log.notice("engine bring-up starting")
        modelManager.update(.preparing("Preparing model…"))
        do {
            try await engine.prepare()
            try await engine.start()
            if let format = engine.inputFormat {
                monitor.setOutputFormat(format)
            }
            monitor.onPCM = { [weak engine] buffer in
                engine?.feed(buffer)
            }
            Self.log.notice("engine ready, inputFormat=\(String(describing: engine.inputFormat))")
            modelManager.update(.ready)
        } catch {
            Self.log.error("engine bring-up FAILED: \(error.localizedDescription, privacy: .public)")
            modelManager.update(.failed(error.localizedDescription))
        }
    }

    /// Doubles every `calmVerdictsPerBackoff` quiet verdicts, capped. Any ad — from the
    /// model or the prefilter — snaps it straight back to the floor.
    private var classifyInterval: TimeInterval {
        let doublings = Double(calmStreak / Tuning.calmVerdictsPerBackoff)
        return min(Tuning.minCallInterval * pow(2, doublings), Tuning.maxCallInterval)
    }

    private func noteVerdict(_ verdict: Classification) {
        calmStreak = verdict.isAd ? 0 : calmStreak + 1
    }

    private func absorb(_ chunk: TranscriptChunk) {
        guard !chunk.text.isEmpty else { return }
        if chunk.isFinal {
            window.append(chunk)
            lastFinalAt = Date()
            finalWords.append(contentsOf: chunk.text.split(separator: " ").map(String.init))
            finalWords = Array(finalWords.suffix(Self.maxTokens))
            rebuildTokens(volatile: [])
        } else {
            rebuildTokens(volatile: chunk.text.split(separator: " ").map(String.init))
        }
    }

    private static let maxTokens = 80

    /// Volatile words are appended live so text appears as it is spoken rather than
    /// waiting for the engine to finalize a phrase.
    private func rebuildTokens(volatile: [String]) {
        let windowWords = Set(window.text.split(separator: " ").suffix(Tuning.windowMaxWords).map(String.init))
        var built: [TranscriptToken] = []
        built.reserveCapacity(finalWords.count + volatile.count)
        for (index, word) in finalWords.enumerated() {
            built.append(TranscriptToken(id: index,
                                         text: word,
                                         inWindow: windowWords.contains(word),
                                         isVolatile: false))
        }
        for (offset, word) in volatile.enumerated() {
            built.append(TranscriptToken(id: finalWords.count + offset,
                                         text: word,
                                         inWindow: true,
                                         isVolatile: true))
        }
        tokens = Array(built.suffix(Self.maxTokens))
        windowWordCount = window.wordCount
    }

    /// One evaluation round: prefilter first (free), remote call only if it can't tell
    /// and the transcript has actually moved.
    private func evaluate() {
        guard Settings.shared.autoMuteEnabled else { return }

        // Leaving a mute clears the window: the phrase that caused it is still sitting
        // there and would immediately re-trigger.
        let isMuted = adController.state.isMuted
        if wasMuted, !isMuted {
            window.reset()
            finalWords = []
            rebuildTokens(volatile: [])
        }
        wasMuted = isMuted

        // A stale phrase sitting in the window would re-trigger for its full lifetime,
        // pinning the mute for 20s after the ad actually stopped. Only let the
        // prefilter speak when the transcript has genuinely moved.
        let stale = isMuted && window.newWordsSinceLastRead == 0

        let text = window.text
        if !stale, !text.isEmpty, let hit = AdPrefilter.check(text) {
            window.markRead()
            calmStreak = 0
            adController.ingest(hit)
            return
        }

        // Silence is the most common way an ad ends — it produces no transcript, so
        // without this the only escape is the fail-open ceiling minutes later.
        if Date().timeIntervalSince(lastFinalAt) > Tuning.silenceEndsAd {
            if adController.state.isMuted {
                adController.ingest(.init(isAd: false, confidence: 0.6, reason: "Audio went quiet"))
            }
            return
        }
        guard !window.isEmpty else { return }

        guard window.newWordsSinceLastRead >= Tuning.minNewWords else { return }
        guard Date().timeIntervalSince(lastClassifyAt) >= classifyInterval else { return }
        window.markRead()
        lastClassifyAt = Date()

        Self.log.notice("classify sending \(text.count) chars: \(text, privacy: .public)")
        // While muted, judge only the newest speech. The full window still holds the
        // ad that caused the mute, so classifying it would keep voting "ad" until it
        // aged out — a long tail of silence after the ad already ended.
        let payload = isMuted
            ? text.split(separator: " ").suffix(Tuning.mutedWindowWords).joined(separator: " ")
            : text

        Task { [classifier, weak self] in
            let verdict = await classifier.classify(window: payload)
            let err = await classifier.lastError
            Self.log.notice("verdict isAd=\(verdict.isAd) conf=\(verdict.confidence) reason=\(verdict.reason, privacy: .public) err=\(err ?? "none", privacy: .public)")
            // A throttled or failed call yields .unknown; that is an absence of
            // evidence, not a vote for "not an ad".
            guard verdict != .unknown else { return }
            await MainActor.run {
                self?.noteVerdict(verdict)
                self?.adController.ingest(verdict)
            }
        }
    }
}
