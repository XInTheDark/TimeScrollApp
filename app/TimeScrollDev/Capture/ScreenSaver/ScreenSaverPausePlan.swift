import Foundation

/// What screen capture should do about the screensaver. A display stream makes an animated
/// screensaver update only as often as the stream samples, so the streams stop while one shows.
enum ScreenSaverPausePlan {
  enum Action: Equatable {
    case none
    case pause
    case resume
  }

  /// Only a running or paused source changes; starting, failed and inactive ones are left to the
  /// capture lifecycle, which reads the screensaver state when it next starts the screen.
  static func action(screenSaverActive: Bool, screenStatus: CaptureSourceStatus) -> Action {
    switch (screenSaverActive, screenStatus) {
    case (true, .running): return .pause
    case (false, .pausedForScreenSaver): return .resume
    default: return .none
    }
  }
}
