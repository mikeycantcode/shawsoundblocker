import SwiftUI

/// Three lines of live transcript. Finalized text is stable; the volatile tail is
/// dimmed so you can watch it get revised in place.
struct TranscriptView: View {
    var finalizedText: String
    var volatileText: String

    private var isEmpty: Bool {
        finalizedText.isEmpty && volatileText.isEmpty
    }

    private var line: Text {
        Text(finalizedText)
            + Text(finalizedText.isEmpty || volatileText.isEmpty ? "" : " ")
            + Text(volatileText).foregroundStyle(.secondary.opacity(0.5))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                Group {
                    if isEmpty {
                        Text("Listening…")
                            .foregroundStyle(.tertiary)
                    } else {
                        line
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(Self.bottomID)
            }
            .frame(height: 42, alignment: .bottom)
            .scrollIndicators(.never)
            .onChange(of: finalizedText) { _, _ in scrollToBottom(proxy) }
            .onChange(of: volatileText) { _, _ in scrollToBottom(proxy) }
            .onAppear { scrollToBottom(proxy) }
        }
    }

    private static let bottomID = "transcript.bottom"

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        proxy.scrollTo(Self.bottomID, anchor: .bottom)
    }
}
