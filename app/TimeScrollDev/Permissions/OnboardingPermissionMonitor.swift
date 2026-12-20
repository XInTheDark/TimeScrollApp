import AppKit
import Combine

/// Holds the setup screen's permission state and re-reads it whenever TimeScroll becomes active,
/// which is when the user comes back from System Settings.
@MainActor
final class OnboardingPermissionMonitor: ObservableObject {
  @Published private(set) var status: OnboardingPermissionStatus

  private let read: () -> OnboardingPermissionStatus
  private var activation: AnyCancellable?

  init(notificationCenter: NotificationCenter = .default,
       read: @escaping () -> OnboardingPermissionStatus = OnboardingPermissionStatus.current) {
    self.read = read
    status = read()
    activation = notificationCenter.publisher(for: NSApplication.didBecomeActiveNotification)
      .sink { [weak self] _ in
        MainActor.assumeIsolated { self?.refresh() }
      }
  }

  func refresh() {
    let latest = read()
    if latest != status { status = latest }
  }

  func requestScreenRecording() {
    Task {
      _ = await Permissions.requestScreenRecording()
      refresh()
    }
  }

  func requestMicrophone() {
    Task {
      _ = await Permissions.requestMicrophone()
      refresh()
    }
  }

  func requestAccessibility() {
    Permissions.requestAccessibility()
  }
}
