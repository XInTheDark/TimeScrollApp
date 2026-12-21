import CoreGraphics

/// Where a restore puts each saved window on the displays connected now. The restore sheet draws
/// it and the restorer moves windows to it, so what is shown is what happens. Pure.
struct TimeWarpRestoreLayout: Equatable {
  struct Placed: Identifiable, Equatable {
    /// Position front to back, 0 first, as saved.
    let id: Int
    let appBundleId: String
    let frame: CGRect
  }

  /// The displays now, the main one first.
  let displays: [TimeWarpDisplay]
  let windows: [Placed]

  /// - Parameter usable: see `TimeWarpUsableFrames`; a display missing from it is used whole.
  init(windows: [TimeWarpWorkspace.Window], displays: [TimeWarpDisplay], usable: [String: CGRect] = [:]) {
    self.displays = displays
    self.windows = windows.map { window in
      Placed(id: window.id, appBundleId: window.appBundleId,
             frame: Self.frame(for: window, displays: displays, usable: usable))
    }
  }

  static func frame(for window: TimeWarpWorkspace.Window, displays: [TimeWarpDisplay],
                    usable: [String: CGRect] = [:]) -> CGRect {
    // A full-screen window has its own Space and is not moved: it fills the display it is on.
    if window.isFullScreen, let main = displays.first {
      return (displays.first { $0.uuid == window.display?.uuid } ?? main).frame
    }
    return TimeWarpWindowGeometry.placement(saved: window.frame, savedDisplay: window.display,
                                            displays: displays, usable: usable)
  }

  /// Everything drawn: the displays, or with none known, the windows themselves.
  var bounds: CGRect {
    let rects = displays.isEmpty ? windows.map(\.frame) : displays.map(\.frame)
    return rects.dropFirst().reduce(rects.first ?? .zero) { $0.union($1) }
  }
}
