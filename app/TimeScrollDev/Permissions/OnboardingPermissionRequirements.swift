import Foundation

/// Which permission cards the setup screen shows, and whether the shown ones block starting capture.
struct OnboardingPermissionRequirements: Equatable {
  let showsScreenRecording: Bool
  let showsMicrophone: Bool
  /// Time Warp uses Accessibility too, so the card can show without being required.
  let showsAccessibility: Bool
  let requiresAccessibility: Bool

  init(selection: CaptureModeSelection,
       directMode: Bool,
       timeWarpEnabled: Bool,
       accessibilityGranted: Bool) {
    showsScreenRecording = selection.requiresScreenRecordingPermission
    showsMicrophone = selection.requiresMicrophonePermission
    showsAccessibility = directMode || timeWarpEnabled || accessibilityGranted
    requiresAccessibility = directMode
  }

  func missingRequired(in status: OnboardingPermissionStatus) -> Bool {
    (showsScreenRecording && !status.screenRecording)
      || (showsMicrophone && !status.microphone)
      || (requiresAccessibility && !status.accessibility)
  }
}

struct OnboardingPermissionStatus: Equatable {
  var screenRecording: Bool
  var accessibility: Bool
  var microphone: Bool

  static func current() -> OnboardingPermissionStatus {
    OnboardingPermissionStatus(
      screenRecording: Permissions.isScreenRecordingGranted(),
      accessibility: Permissions.isAccessibilityGranted(),
      microphone: Permissions.isMicrophoneGranted()
    )
  }
}
