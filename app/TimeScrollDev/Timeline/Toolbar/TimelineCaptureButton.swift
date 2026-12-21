import SwiftUI
import AppKit

/// Start/Stop Capture, with the menu that chooses what is captured.
struct TimelineCaptureButton: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: SettingsStore
    @State private var showCaptureModePopover: Bool = false

    private var isActive: Bool {
        appState.isCapturing || appState.isCaptureStarting
    }

    private var tintColor: Color {
        isActive ? .red : .accentColor
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                toggleCapture()
            } label: {
                Label(isActive ? "Stop Capture" : "Start Capture",
                      systemImage: isActive ? "stop.circle.fill" : "record.circle.fill")
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .padding(.leading, 12)
                    .padding(.trailing, settings.audioFeatureEnabled ? 10 : 12)
                    .frame(maxHeight: .infinity)
            }
            .buttonStyle(SplitSegmentButtonStyle())

            if settings.audioFeatureEnabled {
                Rectangle()
                    .fill(Color.white.opacity(0.26))
                    .frame(width: 1, height: 15)

                Button {
                    showCaptureModePopover.toggle()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.leading, 9)
                        .padding(.trailing, 11)
                        .frame(maxHeight: .infinity)
                }
                .help("Capture modes")
                .accessibilityLabel("Capture modes")
                .buttonStyle(SplitSegmentButtonStyle())
                .popover(isPresented: $showCaptureModePopover, arrowEdge: .bottom) {
                    CaptureModePopover(appState: appState, settings: settings)
                        .padding(12)
                        .frame(width: 250)
                }
            }
        }
        .foregroundStyle(.white)
        .frame(height: 28)
        .background(
            Capsule()
                .fill(tintColor.gradient)
        )
        .overlay(
            Capsule()
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
        )
        .clipShape(Capsule())
        .fixedSize(horizontal: true, vertical: false)
    }

    private func toggleCapture() {
        Task {
            if appState.isCapturing || appState.isCaptureStarting {
                await appState.stopCaptureIfNeeded()
            } else {
                await appState.startCaptureIfNeeded()
                // The button going back to "Start Capture" doesn't say what went wrong.
                if !appState.isCapturing, !appState.isCaptureStarting, let reason = appState.captureFailureMessage {
                    ActionFailureAlert.show("Capture couldn’t start", detail: reason)
                }
            }
        }
    }
}

private struct SplitSegmentButtonStyle: ButtonStyle {
    @State private var isHovered: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background(
                configuration.isPressed
                    ? Color.black.opacity(0.18)
                    : (isHovered ? Color.white.opacity(0.1) : Color.clear)
            )
            .onHover { isHovered = $0 }
    }
}
