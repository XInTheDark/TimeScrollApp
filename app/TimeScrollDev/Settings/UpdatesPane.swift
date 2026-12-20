import SwiftUI
import AppKit

struct UpdatesPane: View {
    @ObservedObject var settings: SettingsStore

    var body: some View {
        Form {
            Section(header: Text("Channel")) {
                Toggle("Include beta updates", isOn: $settings.updateChannelBeta)
                    .onChange(of: settings.updateChannelBeta) { _, _ in applySparkle() }
            }

            Section(header: Text("Automatic Updates")) {
                Toggle("Automatically check for updates", isOn: $settings.enableAutoCheckUpdates)
                    .onChange(of: settings.enableAutoCheckUpdates) { _, _ in applySparkle() }

                Toggle("Automatically download and install updates", isOn: $settings.autoDownloadInstallUpdates)
                    .onChange(of: settings.autoDownloadInstallUpdates) { _, _ in applySparkle() }

                Text("The first time you open TimeScroll after an update, macOS may ask you to confirm.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Section(header: Text("Manual")) {
                Button("Check for Updates…") {
                    NotificationCenter.default.post(name: .TimeScrollCheckForUpdates, object: nil)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { applySparkle() }
    }

    private func applySparkle() {
        NotificationCenter.default.post(name: .TimeScrollApplyUpdatePrefs, object: nil)
    }
}
