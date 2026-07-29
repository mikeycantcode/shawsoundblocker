import AVFoundation
import Combine
import Foundation

/// Owns the whole tap → transcribe → classify → mute chain and the transcript text
/// the panel renders. AppDelegate holds one of these and nothing else.
@MainActor
final class Pipeline: ObservableObject {
    @Published private(set) var finalizedText = ""
    @Published private(set) var volatileText = ""

    let monitor = AudioMonitor()
    let modelManager = ModelManager.shared
    let muteController = MuteController()
    private(set) lazy var adController = AdController(mute: muteController)

    private let classifier = AdClassifier()
    private var window = SlidingWindow()
    private var engine: TranscriptionEngine?
    private var tick: Timer?
    private var started = false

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

        tick = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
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
        volatileText = ""
    }

    private func bringUpEngine(_ engine: TranscriptionEngine) async {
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
            modelManager.update(.ready)
        } catch {
            modelManager.update(.failed(error.localizedDescription))
        }
    }

    private func absorb(_ chunk: TranscriptChunk) {
        guard !chunk.text.isEmpty else { return }
        if chunk.isFinal {
            window.append(chunk)
            volatileText = ""
            finalizedText = window.text
        } else {
            volatileText = chunk.text
        }
    }

    /// One evaluation round: prefilter first (free), remote call only if it can't tell
    /// and the transcript has actually moved.
    private func evaluate() {
        guard Settings.shared.autoMuteEnabled else { return }
        guard !window.isEmpty else { return }

        let text = window.text
        if let hit = AdPrefilter.check(text) {
            window.markRead()
            adController.ingest(hit)
            return
        }

        guard window.newWordsSinceLastRead >= Tuning.minNewWords else { return }
        window.markRead()

        Task { [classifier, weak self] in
            let verdict = await classifier.classify(window: text)
            await MainActor.run { self?.adController.ingest(verdict) }
        }
    }
}
