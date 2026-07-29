import Foundation

// Shared types across the ad-detection pipeline. Changing anything here means
// changing several files at once — keep it small and stable.

/// Result of one classification round.
struct Classification: Sendable, Equatable {
    let isAd: Bool
    let confidence: Double
    let reason: String

    static let unknown = Classification(isAd: false, confidence: 0, reason: "")
}

/// Where the ad state machine currently sits.
enum AdState: Equatable {
    case listening
    case muted(since: Date, reason: String)

    var isMuted: Bool {
        if case .muted = self { return true }
        return false
    }
}

/// Tunables the user can reach, plus the ones we only tune in code.
enum Tuning {
    /// Rolling transcript window handed to the classifier.
    static let windowSeconds: TimeInterval = 20
    static let windowMaxWords = 120
    /// While muted, only the newest words are classified so the ad that triggered the
    /// mute cannot keep voting for itself.
    static let mutedWindowWords = 30
    /// Floor between model calls, used while ads are actively being seen.
    static let minCallInterval: TimeInterval = 1.5
    /// Ceiling once we've backed off. Also the worst-case detection latency for an ad
    /// the free prefilter doesn't catch, so it stays small on purpose.
    static let maxCallInterval: TimeInterval = 8
    /// Consecutive non-ad verdicts before the interval doubles.
    static let calmVerdictsPerBackoff = 3
    /// Don't call at all unless the transcript actually moved.
    static let minNewWords = 5
    /// Consecutive agreeing verdicts required to change state.
    static let votesToMute = 2
    static let votesToUnmute = 2
    /// No new finalized words for this long counts as the ad being over. Silence is
    /// the most common way an ad ends and produces no transcript to classify.
    static let silenceEndsAd: TimeInterval = 4
    /// Never stay muted longer than this — fail open.
    static let maxMuteDuration: TimeInterval = 180
    /// Never unmute faster than this, to avoid flapping on a pause mid-ad.
    static let minMuteDuration: TimeInterval = 5
}

/// One word of transcript, tagged with whether it is inside the slice sent to the
/// classifier and whether the engine may still revise it.
struct TranscriptToken: Identifiable, Equatable {
    let id: Int
    let text: String
    let inWindow: Bool
    let isVolatile: Bool
}
