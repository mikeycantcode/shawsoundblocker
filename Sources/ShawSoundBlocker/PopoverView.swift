import SwiftUI

struct PopoverView: View {
    @ObservedObject var settings: Settings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Automute")
                    .font(.system(size: 15, weight: .semibold))
                Spacer(minLength: 12)
                Toggle("", isOn: $settings.autoMuteEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.large)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

            Text(settings.autoMuteEnabled ? "Muting automatically." : "Automute is off.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 4)

            Divider()
                .padding(.horizontal, 16)
                .padding(.top, 12)

            Button {
                NSApp.terminate(nil)
            } label: {
                Text("Quit Shaw Sound Blocker")
                    .font(.system(size: 13))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(width: 260)
    }
}
