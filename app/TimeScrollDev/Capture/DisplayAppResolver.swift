import AppKit
import CoreGraphics
import Foundation

/// Resolves the topmost visible app on a given display for multi-display capture so secondary
/// monitors are labelled with their own visible app rather than the globally frontmost app.
/// Thread-safe short-lived window list cache shared across display streams during multi-display capture.
final class DisplayAppResolver: @unchecked Sendable {
  struct WindowSample: Equatable {
    let pid: pid_t
    let frame: CGRect
    let bundleId: String?
    let appName: String?
    let windowID: CGWindowID

    init(pid: pid_t,
         frame: CGRect,
         bundleId: String?,
         appName: String?,
         windowID: CGWindowID = 0) {
      self.pid = pid
      self.frame = frame
      self.bundleId = bundleId
      self.appName = appName
      self.windowID = windowID
    }
  }

  struct ResolvedDisplayApp: Equatable {
    let bundleId: String?
    let name: String?
    let isFrontmost: Bool
    let windowID: CGWindowID
  }

  private static let cacheDuration: TimeInterval = 0.5

  private let lock = NSLock()
  private let ownBundleId: String?
  private let windowProvider: () -> [WindowSample]
  private var cachedWindows: [WindowSample] = []
  private var cachedAt: TimeInterval = -.infinity

  init(ownBundleId: String? = Bundle.main.bundleIdentifier,
       windowProvider: @escaping () -> [WindowSample] = DisplayAppResolver.liveWindows) {
    self.ownBundleId = ownBundleId
    self.windowProvider = windowProvider
  }

  /// Returns the app and window identity visible on `displayBounds`, along with whether this
  /// display holds the globally frontmost app. Secondary displays keep their own topmost window
  /// identity so app switches on another monitor do not disturb their dedup context.
  func resolve(for displayBounds: CGRect,
               frontmost: (bundleId: String?, name: String?),
               frontmostPID: pid_t,
               blacklistedBundleIds: Set<String>) -> ResolvedDisplayApp {
    guard displayBounds.width > 0, displayBounds.height > 0 else {
      return ResolvedDisplayApp(bundleId: frontmost.bundleId, name: frontmost.name, isFrontmost: true, windowID: 0)
    }
    let windows = currentWindows()
    let best = Self.topmostWindow(on: displayBounds,
                                  in: windows,
                                  ownBundleId: ownBundleId,
                                  blacklistedBundleIds: blacklistedBundleIds)
    if let best {
      if best.pid == frontmostPID {
        return ResolvedDisplayApp(bundleId: frontmost.bundleId, name: frontmost.name, isFrontmost: true, windowID: best.windowID)
      }
      if best.bundleId != nil || best.appName != nil {
        return ResolvedDisplayApp(bundleId: best.bundleId, name: best.appName, isFrontmost: false, windowID: best.windowID)
      }
    }
    // No normal window on this display (e.g. empty desktop). Treat it as secondary if the frontmost
    // app has a visible window on another display, so switching apps there does not wake this screen.
    let frontmostElsewhere = frontmostPID > 0 && windows.contains { $0.pid == frontmostPID }
    return ResolvedDisplayApp(bundleId: frontmost.bundleId, name: frontmost.name, isFrontmost: !frontmostElsewhere, windowID: 0)
  }

  /// Returns the app to stamp onto a snapshot from `displayBounds`.
  /// Falls back to `frontmost` when `frontmost` already owns a visible window on this display or
  /// when no other normal window is visible on the display.
  func resolveApp(for displayBounds: CGRect,
                  frontmost: (bundleId: String?, name: String?),
                  frontmostPID: pid_t,
                  blacklistedBundleIds: Set<String>) -> (bundleId: String?, name: String?) {
    let resolved = resolve(for: displayBounds,
                           frontmost: frontmost,
                           frontmostPID: frontmostPID,
                           blacklistedBundleIds: blacklistedBundleIds)
    return (resolved.bundleId, resolved.name)
  }

  /// Pure selection logic: front-to-back window list, returning the first normal window whose
  /// primary overlap (or meaningful area) lies on `displayBounds`.
  static func topmostWindow(on displayBounds: CGRect,
                            in windows: [WindowSample],
                            ownBundleId: String?,
                            blacklistedBundleIds: Set<String>) -> WindowSample? {
    let minArea: CGFloat = 64 * 64
    for window in windows {
      if let bid = window.bundleId {
        if bid == ownBundleId || blacklistedBundleIds.contains(bid) { continue }
      }
      let overlap = window.frame.intersection(displayBounds)
      guard !overlap.isNull else { continue }
      let overlapArea = overlap.width * overlap.height
      let totalArea = max(1, window.frame.width * window.frame.height)
      if overlapArea >= minArea && overlapArea >= totalArea * 0.2 {
        return window
      }
    }
    return nil
  }

  private func currentWindows() -> [WindowSample] {
    lock.lock()
    defer { lock.unlock() }
    let now = ProcessInfo.processInfo.systemUptime
    if now - cachedAt > Self.cacheDuration {
      cachedWindows = windowProvider()
      cachedAt = now
    }
    return cachedWindows
  }

  private static func liveWindows() -> [WindowSample] {
    let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    var appCache: [pid_t: (bundleId: String?, name: String?)] = [:]
    var samples: [WindowSample] = []
    samples.reserveCapacity(raw.count)
    for info in raw {
      guard (info[kCGWindowLayer as String] as? Int) == 0,
            let pid = info[kCGWindowOwnerPID as String] as? pid_t,
            let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
            let frame = CGRect(dictionaryRepresentation: boundsDict),
            frame.width >= 32, frame.height >= 32 else {
        continue
      }
      if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 {
        continue
      }
      let resolved: (bundleId: String?, name: String?)
      if let cached = appCache[pid] {
        resolved = cached
      } else {
        let app = NSRunningApplication(processIdentifier: pid)
        let ownerName = info[kCGWindowOwnerName as String] as? String
        let pair = (app?.bundleIdentifier, app?.localizedName ?? ownerName)
        appCache[pid] = pair
        resolved = pair
      }
      let windowID = (info[kCGWindowNumber as String] as? NSNumber).map { CGWindowID($0.uint32Value) } ?? 0
      samples.append(WindowSample(pid: pid, frame: frame, bundleId: resolved.bundleId, appName: resolved.name, windowID: windowID))
    }
    return samples
  }
}
