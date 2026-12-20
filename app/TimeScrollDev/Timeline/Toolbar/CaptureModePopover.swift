import SwiftUI
import AppKit

/// Chooses between screen and audio capture, and shows why a source is not running.
struct CaptureModePopover: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: SettingsStore

    private var isAudioCaptureModeEnabled: Bool {
        settings.audioFeatureEnabled && settings.captureAudioEnabled
    }

    private var isWhisperModelInstalled: Bool {
        WhisperModelStore.isModelAvailable(settings.whisperModelID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Capture Modes")
                .font(.headline)

            // One of the two stays on.
            Toggle("Screen", isOn: captureModeBinding(kind: .screen))
                .toggleStyle(.checkbox)
                .disabled(settings.captureScreenEnabled && !isAudioCaptureModeEnabled)

            Toggle("Audio", isOn: captureModeBinding(kind: .audio))
                .toggleStyle(.checkbox)
                .disabled(isAudioCaptureModeEnabled && !settings.captureScreenEnabled)

            if isAudioCaptureModeEnabled && !isWhisperModelInstalled {
                Label("Download the selected Whisper model in Preferences before audio capture can start.",
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            if let error = appState.screenCaptureStatus.errorMessage {
                Label("Screen: \(error)", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            if let error = appState.microphoneCaptureStatus.errorMessage {
                Label("Microphone: \(error)", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            if let error = appState.systemAudioCaptureStatus.errorMessage {
                Label("System audio: \(error)", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            if appState.microphoneCaptureStatus == .pausedForVault
                || appState.systemAudioCaptureStatus == .pausedForVault {
                Label("Audio is paused while the vault is locked.", systemImage: "lock")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Text("Audio uses the microphone and system-audio sources you’ve enabled in Preferences → Audio.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func captureModeBinding(kind: CaptureKind) -> Binding<Bool> {
        Binding(
            get: {
                switch kind {
                case .screen:
                    return settings.captureScreenEnabled
                case .audio:
                    return isAudioCaptureModeEnabled
                }
            },
            set: { enabled in
                switch kind {
                case .screen:
                    guard enabled || isAudioCaptureModeEnabled else { return }
                    settings.captureScreenEnabled = enabled
                case .audio:
                    guard settings.audioFeatureEnabled else { return }
                    guard enabled || settings.captureScreenEnabled else { return }
                    settings.captureAudioEnabled = enabled
                    if enabled,
                       !settings.captureMicrophoneEnabled,
                       !settings.captureSystemAudioEnabled {
                        settings.captureMicrophoneEnabled = true
                    }
                }

                Task { @MainActor in
                    await AppState.shared.restartCaptureIfRunning()
                }
            }
        )
    }
}
