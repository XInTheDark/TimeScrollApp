import Foundation

enum CaptureSourceStatus: Equatable {
  case inactive
  case starting
  case running
  case pausedForVault
  /// Screen only: its streams are stopped while a screensaver shows.
  case pausedForScreenSaver
  case failed(String)

  var isRunning: Bool {
    self == .running
  }

  var errorMessage: String? {
    guard case .failed(let message) = self else { return nil }
    return message
  }
}
