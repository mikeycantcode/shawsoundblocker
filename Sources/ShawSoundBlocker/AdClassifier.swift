import Foundation

// Transcript window → free local prefilter → cheap remote classifier.
// Nothing in here throws; the pipeline always gets a Classification back.

/// Rolling window of finalized transcript text.
///
/// Bounded twice over — by wall clock and by word count, whichever bites first —
/// so token cost per call stays flat no matter how long the app runs.
struct SlidingWindow {
    private struct Entry {
        let at: Date
        let words: [String]
    }

    /// ~4 characters per token is close enough for a 600-token ceiling.
    private static let maxCharacters = 600 * 4

    private var entries: [Entry] = []
    private var unreadWords = 0

    /// Appends finalized text and drops anything that fell out of the window.
    mutating func append(_ text: String, at date: Date = Date()) {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return }
        entries.append(Entry(at: date, words: words))
        unreadWords += words.count
        trim(now: date)
    }

    mutating func append(_ chunk: TranscriptChunk, at date: Date = Date()) {
        guard chunk.isFinal else { return }
        append(chunk.text, at: date)
    }

    /// Window contents, front-truncated to the token cap.
    var text: String {
        let joined = entries.flatMap(\.words).joined(separator: " ")
        guard joined.count > Self.maxCharacters else { return joined }
        let tail = joined.suffix(Self.maxCharacters)
        // Don't hand the model a half word.
        if let space = tail.firstIndex(of: " ") {
            return String(tail[tail.index(after: space)...])
        }
        return String(tail)
    }

    var wordCount: Int { entries.reduce(0) { $0 + $1.words.count } }

    var isEmpty: Bool { entries.isEmpty }

    /// New words since the last `markRead()` — the debounce input.
    var newWordsSinceLastRead: Int { unreadWords }

    mutating func markRead() { unreadWords = 0 }

    mutating func reset() {
        entries.removeAll()
        unreadWords = 0
    }

    /// Drops entries older than the window, then trims oldest-first to the word cap.
    private mutating func trim(now: Date) {
        let cutoff = now.addingTimeInterval(-Tuning.windowSeconds)
        entries.removeAll { $0.at < cutoff }

        var total = wordCount
        while total > Tuning.windowMaxWords, var oldest = entries.first.map({ $0.words }) {
            let excess = total - Tuning.windowMaxWords
            if oldest.count <= excess {
                entries.removeFirst()
                total -= oldest.count
            } else {
                oldest.removeFirst(excess)
                entries[0] = Entry(at: entries[0].at, words: oldest)
                total = Tuning.windowMaxWords
            }
        }
    }
}

/// Keyword/regex fast path. Free, instant, and catches the most common ad openers
/// before the round trip can finish.
enum AdPrefilter {
    /// Extend freely — matching is case-insensitive substring.
    static let strongAdPhrases: [String] = [
        "brought to you by",
        "sponsored by",
        "this episode is supported by",
        "use code",
        "promo code",
        "promo link",
        "terms and conditions apply",
        "limited time offer",
        "call now",
        "percent off your first",
        "start your free trial"
    ]

    /// "visit example.com/deal" and friends.
    private static let urlPattern: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\bvisit\s+[\w-]+\.(?:com|net|org|co|io)/[\w\-/]+"#,
        options: [.caseInsensitive])

    /// `nil` means undecided — the common case, and the caller's cue to ask the model.
    static func check(_ text: String) -> Classification? {
        let haystack = text.lowercased()
        guard !haystack.isEmpty else { return nil }

        for phrase in strongAdPhrases where haystack.contains(phrase) {
            return Classification(isAd: true, confidence: 0.95,
                                  reason: "Ad phrase: \u{201C}\(phrase)\u{201D}")
        }

        if let regex = urlPattern {
            let range = NSRange(haystack.startIndex..<haystack.endIndex, in: haystack)
            if let match = regex.firstMatch(in: haystack, range: range),
               let matched = Range(match.range, in: haystack) {
                return Classification(isAd: true, confidence: 0.95,
                                      reason: "Promo URL: \u{201C}\(haystack[matched])\u{201D}")
            }
        }

        return nil
    }
}

/// Remote classifier over OpenRouter.
///
/// The key is baked in at build time (`Secrets.openRouterKey`) — there is no key UI
/// and nothing to configure. Every failure path degrades to a Classification rather
/// than an error, so a dead network can never wedge the pipeline.
actor AdClassifier {
    /// Free IDs churn; keep this settable so a delisting is a config change.
    var model = "qwen/qwen3.7-flash"

    private(set) var lastError: String?
    private var lastResult: Classification = .unknown
    private var lastCallAt: Date?

    private let endpoint = URL(string: "https://openrouter.ai/api/v1/chat/completions")!
    private let session: URLSession

    private static let systemPrompt = """
        You classify short transcript windows from live audio. Decide whether the \
        CURRENT moment is an advertisement (product pitch, sponsor read, promo, \
        station ID) rather than program content. Transcripts are noisy and may be \
        fragmentary. If uncertain, isAd=false. Reply with json only, matching: \
        {"isAd": boolean, "confidence": number 0-1, "reason": short string}
        """

    init(session: URLSession = .shared) {
        self.session = session
    }

    func setModel(_ id: String) { model = id }

    func classify(window: String) async -> Classification {
        // Rate limit is enforced here rather than at the call site so every caller gets it.
        if let last = lastCallAt, Date().timeIntervalSince(last) < Tuning.minCallInterval {
            return lastResult
        }
        guard let key = Secrets.openRouterKey, !key.isEmpty else {
            return fail("No API key embedded in this build")
        }
        let trimmed = window.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unknown }

        lastCallAt = Date()

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("https://github.com/shawsoundblocker", forHTTPHeaderField: "HTTP-Referer")
        request.setValue("Shaw Sound Blocker", forHTTPHeaderField: "X-Title")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body(for: trimmed))

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return fail("Malformed response")
            }
            switch http.statusCode {
            case 200:
                return decode(data)
            case 404:
                return fail("Model unavailable — prefilter only")
            case 401, 403:
                return fail("API key rejected (HTTP \(http.statusCode))")
            case 429:
                return fail("Rate limited by OpenRouter")
            default:
                return fail("Classifier HTTP \(http.statusCode)")
            }
        } catch {
            return fail("Network error: \(error.localizedDescription)")
        }
    }

    private func body(for window: String) -> [String: Any] {
        [
            "model": model,
            "temperature": 0,
            "max_tokens": 200,
            "reasoning": ["enabled": false],
            "messages": [
                ["role": "system", "content": Self.systemPrompt],
                ["role": "user", "content": window]
            ],
            "response_format": [
                "type": "json_schema",
                "json_schema": [
                    "name": "ad_classification",
                    "strict": true,
                    "schema": [
                        "type": "object",
                        "properties": [
                            "isAd": ["type": "boolean"],
                            "confidence": ["type": "number"],
                            "reason": ["type": "string"]
                        ],
                        "required": ["isAd", "confidence", "reason"],
                        "additionalProperties": false
                    ]
                ]
            ]
        ]
    }

    /// Model content is a JSON *string* inside the chat envelope; both layers can be junk.
    private func decode(_ data: Data) -> Classification {
        guard
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = root["choices"] as? [[String: Any]],
            let message = choices.first?["message"] as? [String: Any],
            let content = message["content"] as? String,
            let payload = try? JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any],
            let isAd = payload["isAd"] as? Bool
        else {
            return fail("Malformed classifier response")
        }
        let confidence = (payload["confidence"] as? Double).map { min(max($0, 0), 1) } ?? 0
        let reason = payload["reason"] as? String ?? ""
        lastError = nil
        lastResult = Classification(isAd: isAd, confidence: confidence, reason: reason)
        return lastResult
    }

    private func fail(_ message: String) -> Classification {
        lastError = message
        lastResult = .unknown
        return lastResult
    }
}
