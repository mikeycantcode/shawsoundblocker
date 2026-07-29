import AVFoundation
import Foundation

/// One piece of transcript from an engine. `isFinal` text is stable and is what
/// feeds the classifier; volatile text is a live guess shown in the UI only.
struct TranscriptChunk: Sendable {
    let text: String
    let isFinal: Bool
}

/// Engines are swappable: Apple's SpeechAnalyzer ships today, downloadable models
/// (Parakeet, Whisper) slot in behind the same protocol later.
protocol TranscriptionEngine: AnyObject {
    /// Format the engine wants buffers in; the tap is converted to match.
    var inputFormat: AVAudioFormat? { get }

    func prepare() async throws
    func start() async throws
    func feed(_ buffer: AVAudioPCMBuffer)
    func stop()

    var onChunk: ((TranscriptChunk) -> Void)? { get set }
}

/// A model the user can select in the model manager.
struct ModelDescriptor: Identifiable, Hashable {
    enum Availability: Hashable {
        /// Ships with the OS — nothing to fetch beyond a locale asset.
        case builtIn
        /// Needs a download before it can be used. Not implemented yet.
        case downloadable(sizeBytes: Int64, url: URL)
    }

    let id: String
    let name: String
    let detail: String
    let availability: Availability

    var isBuiltIn: Bool {
        if case .builtIn = availability { return true }
        return false
    }
}

/// Registry of transcription models plus their on-disk state.
///
/// Today it holds exactly one entry — Apple's SpeechAnalyzer — but the shape is the
/// one downloadable engines will use, so adding Parakeet is a registry entry and an
/// engine class rather than a refactor.
@MainActor
final class ModelManager: ObservableObject {
    static let shared = ModelManager()

    enum State: Equatable {
        case idle
        case preparing(String)
        case downloading(progress: Double)
        case ready
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published var selectedModelID: String {
        didSet { UserDefaults.standard.set(selectedModelID, forKey: "selectedModelID") }
    }

    let models: [ModelDescriptor] = [
        ModelDescriptor(
            id: "apple.speechanalyzer",
            name: "Apple SpeechAnalyzer",
            detail: "Built in · on-device · no download",
            availability: .builtIn)
    ]

    var selected: ModelDescriptor {
        models.first { $0.id == selectedModelID } ?? models[0]
    }

    /// Where downloaded models will live. Kept out of the app bundle so uninstalling
    /// is a single `rm -rf` of a documented path.
    static var modelsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask)[0]
        return base.appendingPathComponent("ShawSoundBlocker/Models", isDirectory: true)
    }

    /// Total bytes currently occupied by downloaded models.
    static func installedBytes() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: modelsDirectory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
        }
        return total
    }

    /// Removes every downloaded model. Built-in engines are unaffected.
    static func removeAllDownloads() throws {
        try? FileManager.default.removeItem(at: modelsDirectory)
    }

    private init() {
        selectedModelID = UserDefaults.standard.string(forKey: "selectedModelID")
            ?? "apple.speechanalyzer"
    }

    func makeEngine() -> TranscriptionEngine {
        // Only one engine today; the switch is the extension point.
        switch selected.id {
        default: return SpeechAnalyzerEngine()
        }
    }

    func update(_ newState: State) { state = newState }
}
