import SwiftUI

/// Live transcript. Recent words are bright and fade toward the past; a caption marks
/// how much of it is currently inside the slice sent to the classifier.
struct TranscriptView: View {
    var tokens: [TranscriptToken]
    var windowWordCount: Int

    private let lines = 3
    private let lineHeight: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Group {
                if tokens.isEmpty {
                    Text("Listening…").foregroundStyle(.tertiary)
                } else {
                    text
                }
            }
            .font(.system(size: 11))
            .lineLimit(lines, reservesSpace: true)
            // Head truncation is the whole trick: overflow is dropped from the start,
            // so the newest word is always the last thing on screen.
            .truncationMode(.head)
            .frame(maxWidth: .infinity, alignment: .bottomLeading)
            .textSelection(.enabled)

            caption
        }
    }

    /// One run per word so opacity can ramp across the line — newest is full white.
    private var text: Text {
        let total = max(tokens.count - 1, 1)
        return tokens.enumerated().reduce(Text("")) { partial, pair in
            let (index, token) = pair
            let recency = Double(index) / Double(total)
            let opacity = 0.28 + 0.72 * pow(recency, 1.8)
            return partial + Text(token.text + " ")
                .foregroundColor(.primary.opacity(token.isVolatile ? opacity * 0.7 : opacity))
        }
    }

    private var caption: some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 1)
                .fill(Color.accentColor.opacity(0.85))
                .frame(width: 2, height: 8)
            Text("\(windowWordCount) words in classifier window")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
        }
        .opacity(windowWordCount > 0 ? 1 : 0)
    }
}
