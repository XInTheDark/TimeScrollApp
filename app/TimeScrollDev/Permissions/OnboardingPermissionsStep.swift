import SwiftUI

/// The setup screen's permission cards.
struct OnboardingPermissionsStep: View {
  let requirements: OnboardingPermissionRequirements
  let status: OnboardingPermissionStatus
  let capturesOnlySystemAudio: Bool
  let monitor: OnboardingPermissionMonitor

  var body: some View {
    VStack(spacing: 12) {
      if requirements.showsScreenRecording {
        PermissionCard(
          title: "Screen Recording",
          description: capturesOnlySystemAudio
            ? "Required for system-audio capture."
            : "Allows TimeScroll to capture screenshots and any system-audio streams you enabled.",
          granted: status.screenRecording,
          grantLabel: "Grant Screen Recording",
          grantSystemImage: "hand.raised",
          grant: monitor.requestScreenRecording,
          openSettings: { Permissions.open(.screenRecording) }
        )
      }

      if requirements.showsMicrophone {
        PermissionCard(
          title: "Microphone",
          description: "Required to capture microphone audio segments.",
          granted: status.microphone,
          grantLabel: "Grant Microphone",
          grantSystemImage: "mic",
          grant: monitor.requestMicrophone,
          openSettings: { Permissions.open(.microphone) }
        )
      }

      if requirements.showsAccessibility {
        PermissionCard(
          title: "Accessibility",
          description: "Required for Direct mode to read text with low energy.",
          granted: status.accessibility,
          grantLabel: "Grant Accessibility",
          grantSystemImage: "hand.tap",
          grant: monitor.requestAccessibility,
          openSettings: { Permissions.open(.accessibility) }
        )
      }

      if requirements.missingRequired(in: status) {
        Label("If TimeScroll already shows as enabled in System Settings but is still not granted here, remove it from the list with the minus (−) button, then add it again.",
              systemImage: "info.circle")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}

private struct PermissionCard: View {
  let title: String
  let description: String
  let granted: Bool
  let grantLabel: String
  let grantSystemImage: String
  let grant: () -> Void
  let openSettings: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .center, spacing: 10) {
        Circle()
          .fill(granted ? Color.green : Color.orange)
          .frame(width: 12, height: 12)
          .overlay(Circle().strokeBorder(Color.black.opacity(0.05), lineWidth: 0.5))
          .accessibilityLabel(granted ? "Granted" : "Not Granted")
        VStack(alignment: .leading, spacing: 2) {
          Text(title)
            .font(.headline)
          Text(description)
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        Spacer()
      }
      HStack(spacing: 8) {
        if granted {
          Label("Granted", systemImage: "checkmark")
            .foregroundStyle(.green)
        } else {
          Button(action: grant) {
            Label(grantLabel, systemImage: grantSystemImage)
          }
          .buttonStyle(.borderedProminent)

          Button(action: openSettings) {
            Label("Open System Settings", systemImage: "gear")
          }
          .buttonStyle(.bordered)
        }
        Spacer()
      }
    }
    .padding(14)
    .background(.regularMaterial)
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
    )
  }
}
