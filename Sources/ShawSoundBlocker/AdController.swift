import Combine
import Foundation
import os

/// The ad state machine (SPEC §4). Hysteresis in, mute decisions out.
///
/// Consecutive agreeing verdicts are what move state — one stray classification
/// never does. The hard ceiling exists because failing open is always better than
/// leaving someone silently muted.
@MainActor
final class AdController: ObservableObject {
    @Published private(set) var state: AdState = .listening
    @Published private(set) var lastReason: String = ""

    /// Confidence at which we skip the vote and mute on the spot — the prefilter's
    /// strong-hit path reports 1.0 here.
    static let strongHitConfidence = 0.95
    /// Below this a positive verdict doesn't even count as a vote.
    static let voteConfidence = 0.7

    private let mute: MuteController
    private var adVotes = 0
    private var contentVotes = 0
    private var ceiling: Timer?
    private var cancellables: Set<AnyCancellable> = []

    init(mute: MuteController, settings: Settings = .shared) {
        self.mute = mute
        settings.$autoMuteEnabled
            .dropFirst()
            .sink { [weak self] enabled in
                guard let self, !enabled else { return }
                self.disengage(reason: "Automute off")
            }
            .store(in: &cancellables)
    }

    deinit { ceiling?.invalidate() }

    /// Seconds spent in the current mute, for the UI countdown. Zero while listening.
    var mutedElapsed: TimeInterval {
        guard case .muted(let since, _) = state else { return 0 }
        return Date().timeIntervalSince(since)
    }

    // MARK: - Transitions

    func ingest(_ classification: Classification) {
        guard Settings.shared.autoMuteEnabled else { return }

        switch state {
        case .listening:
            guard classification.isAd else {
                adVotes = 0
                return
            }
            if classification.confidence >= Self.strongHitConfidence {
                enterMuted(reason: classification.reason)
                return
            }
            guard classification.confidence >= Self.voteConfidence else {
                adVotes = 0
                return
            }
            adVotes += 1
            if adVotes >= Tuning.votesToMute {
                enterMuted(reason: classification.reason)
            }

        case .muted(let since, _):
            guard !classification.isAd else {
                contentVotes = 0
                return
            }
            contentVotes += 1
            guard contentVotes >= Tuning.votesToUnmute else { return }
            // Don't flap on a pause mid-ad; the votes stay banked until the floor passes.
            guard Date().timeIntervalSince(since) >= Tuning.minMuteDuration else { return }
            enterListening(reason: classification.reason.isEmpty ? "Ad ended" : classification.reason)
        }
    }

    private func enterMuted(reason: String) {
        mute.mute()
        Logger(subsystem: "com.shaw.shawsoundblocker", category: "ad").notice("MUTE: \(reason, privacy: .public) muted=\(self.mute.isMuted)")
        state = .muted(since: Date(), reason: reason)
        lastReason = reason
        resetVotes()

        ceiling?.invalidate()
        ceiling = Timer.scheduledTimer(withTimeInterval: Tuning.maxMuteDuration, repeats: false) {
            [weak self] _ in
            MainActor.assumeIsolated {
                self?.enterListening(reason: "Mute ceiling reached")
            }
        }
    }

    private func enterListening(reason: String) {
        ceiling?.invalidate()
        ceiling = nil
        mute.restore()
        Logger(subsystem: "com.shaw.shawsoundblocker", category: "ad").notice("UNMUTE")
        state = .listening
        lastReason = reason
        resetVotes()
    }

    /// Automute was switched off — give the volume back immediately.
    private func disengage(reason: String) {
        guard state.isMuted else {
            resetVotes()
            return
        }
        enterListening(reason: reason)
    }

    private func resetVotes() {
        adVotes = 0
        contentVotes = 0
    }
}
