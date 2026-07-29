import AVFoundation
import Foundation
import Speech

/// Apple's on-device speech stack (macOS 26): `SpeechTranscriber` inside a
/// `SpeechAnalyzer`, fed by an `AsyncStream` of PCM buffers.
///
/// Nothing is downloaded except the locale asset, which the OS manages for us —
/// `prepare()` installs it if missing and reports progress along the way.
@available(macOS 26, *)
final class SpeechAnalyzerEngine: TranscriptionEngine {
    var onChunk: ((TranscriptChunk) -> Void)?
    /// `(fraction 0...1, human-readable stage)`. Called on the main thread.
    var onPrepareProgress: ((Double, String) -> Void)?

    private(set) var inputFormat: AVAudioFormat?

    private let locale: Locale
    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var progressObservation: NSKeyValueObservation?

    init(locale: Locale = .current) {
        self.locale = locale
    }

    // MARK: - Lifecycle

    func prepare() async throws {
        let target = try await resolvedLocale()
        report(0, "Checking language model…")

        let installed = await SpeechTranscriber.installedLocales
        if installed.contains(where: { $0.matches(target) }) {
            report(1, "Ready")
            return
        }

        let probe = SpeechTranscriber(locale: target,
                                      transcriptionOptions: [],
                                      reportingOptions: [],
                                      attributeOptions: [])
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [probe]) else {
            report(1, "Ready")
            return
        }

        let progress = request.progress
        progressObservation = progress.observe(\.fractionCompleted, options: [.initial, .new]) {
            [weak self] progress, _ in
            self?.report(progress.fractionCompleted, "Downloading language model…")
        }
        defer {
            progressObservation?.invalidate()
            progressObservation = nil
        }

        try await request.downloadAndInstall()
        report(1, "Ready")
    }

    func start() async throws {
        stop()

        let target = try await resolvedLocale()
        let transcriber = SpeechTranscriber(locale: target,
                                            transcriptionOptions: [],
                                            reportingOptions: [.volatileResults],
                                            attributeOptions: [])
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        inputFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
            ?? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                             channels: 1, interleaved: false)

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        self.transcriber = transcriber
        self.analyzer = analyzer
        self.continuation = continuation

        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    let chunk = TranscriptChunk(text: String(result.text.characters),
                                                isFinal: result.isFinal)
                    await MainActor.run { self?.onChunk?(chunk) }
                }
            } catch {
                // A cancelled or torn-down analyzer ends the sequence; nothing to report.
            }
        }

        try await analyzer.start(inputSequence: stream)
    }

    /// Called from AudioMonitor's converter queue — must not block.
    func feed(_ buffer: AVAudioPCMBuffer) {
        continuation?.yield(AnalyzerInput(buffer: buffer))
    }

    func stop() {
        continuation?.finish()
        continuation = nil

        if let analyzer {
            Task { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
        }
        analyzer = nil
        transcriber = nil

        resultsTask?.cancel()
        resultsTask = nil

        progressObservation?.invalidate()
        progressObservation = nil
    }

    // MARK: - Helpers

    /// The user's locale if the transcriber supports it, otherwise the closest
    /// supported match on language alone, otherwise en-US.
    private func resolvedLocale() async throws -> Locale {
        let supported = await SpeechTranscriber.supportedLocales
        if let exact = supported.first(where: { $0.matches(locale) }) { return exact }
        if let language = locale.language.languageCode?.identifier,
           let loose = supported.first(where: { $0.language.languageCode?.identifier == language }) {
            return loose
        }
        guard let fallback = supported.first(where: { $0.identifier(.bcp47) == "en-US" })
            ?? supported.first else {
            throw EngineError.noSupportedLocale
        }
        return fallback
    }

    private func report(_ fraction: Double, _ stage: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onPrepareProgress?(fraction, stage)
        }
    }

    enum EngineError: Error, CustomStringConvertible {
        case noSupportedLocale

        var description: String {
            switch self {
            case .noSupportedLocale:
                return "No on-device speech model is available for your language."
            }
        }
    }
}

private extension Locale {
    func matches(_ other: Locale) -> Bool {
        identifier(.bcp47) == other.identifier(.bcp47)
    }
}
