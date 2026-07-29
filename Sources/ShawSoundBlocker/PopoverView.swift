import SwiftUI

struct PopoverView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var monitor: AudioMonitor

    private var nowPlaying: String {
        if let failure = monitor.failure { return failure }
        if monitor.sources.isEmpty { return "Nothing playing" }
        return monitor.sources.joined(separator: ", ")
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

            DitherChart(bands: monitor.bands)
                .frame(height: 56)

            Text(nowPlaying)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)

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
        .frame(width: 230)
    }
}
