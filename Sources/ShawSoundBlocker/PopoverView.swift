import SwiftUI

struct PopoverView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var monitor: AudioMonitor
    @ObservedObject var adController: AdController
    @ObservedObject var modelManager: ModelManager
    /// Transcript text is passed in rather than pulled, so whichever object owns it
    /// can change without touching this view.
    var finalizedText: String = ""
    var volatileText: String = ""

    /// Ticks once a second so the mute counter advances.
    @State private var now = Date()
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var nowPlaying: String {
        if let failure = monitor.failure { return failure }
        if monitor.sources.isEmpty { return "Nothing playing" }
        return monitor.sources.joined(separator: ", ")
    }

    private var isMuted: Bool { adController.state.isMuted }

    private var mutedSeconds: Int {
        guard case .muted(let since, _) = adController.state else { return 0 }
        return max(0, Int(now.timeIntervalSince(since)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Automute")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                Toggle("", isOn: $settings.autoMuteEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            statePill

            DitherChart(bands: monitor.bands)
                .frame(height: 56)
                .colorMultiply(isMuted ? Color(red: 1, green: 0.42, blue: 0.38) : .white)
                .animation(.easeInOut(duration: 0.2), value: isMuted)

            if !adController.lastReason.isEmpty {
                Text(adController.lastReason)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            TranscriptView(finalizedText: finalizedText, volatileText: volatileText)

            Text(nowPlaying)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Divider()

            modelRow

            Divider()

            Button {
                NSApp.terminate(nil)
            } label: {
                Text("Quit")
                    .font(.system(size: 12))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .frame(width: 260)
        .onReceive(clock) { now = $0 }
    }

    private var statePill: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(isMuted ? Color.red : Color.green)
                .frame(width: 6, height: 6)
            Text(isMuted ? "Ad — muted" : "Listening")
                .font(.system(size: 11, weight: .medium))
            if isMuted {
                Text("\(mutedSeconds)s")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill(.quaternary))
    }

    @ViewBuilder
    private var modelRow: some View {
        HStack(spacing: 6) {
            Text(modelManager.selected.name)
                .font(.system(size: 11))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            switch modelManager.state {
            case .idle:
                Text("Idle").font(.system(size: 11)).foregroundStyle(.secondary)
            case .preparing(let what):
                Text(what).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            case .downloading(let progress):
                ProgressView(value: progress)
                    .controlSize(.small)
                    .frame(width: 70)
            case .ready:
                Text("Ready").font(.system(size: 11)).foregroundStyle(.secondary)
            case .failed(let message):
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }
}
