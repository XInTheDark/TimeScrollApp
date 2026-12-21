import AppKit

/// Resolves which captured display is "active": the one holding the frontmost app's frontmost
/// window, or the one under the mouse when that app has no window. Used by the "Active display"
/// capture mode so only that display's stream persists frames.
/// Only called from the capture output queue, so the cache needs no lock.
final class ActiveDisplayTracker {
    private static let cacheDuration: TimeInterval = 0.5

    private let displayIDs: [CGDirectDisplayID]
    private var cached: CGDirectDisplayID?
    private var cachedAt: TimeInterval = -.infinity

    init(displayIDs: [CGDirectDisplayID]) {
        self.displayIDs = displayIDs
    }

    func isActive(_ displayID: CGDirectDisplayID) -> Bool {
        activeDisplayID() == displayID
    }

    /// Returns the captured display holding `pid`'s frontmost window (or the current frontmost app
    /// when `pid` is nil), falling back to the display under the pointer.
    func activeDisplayID(forPID pid: pid_t? = nil, forceRefresh: Bool = false) -> CGDirectDisplayID? {
        let now = ProcessInfo.processInfo.systemUptime
        if forceRefresh || pid != nil || now - cachedAt > Self.cacheDuration {
            let resolved = resolve(forPID: pid ?? AppActivityTracker.shared.currentProcessIdentifier)
            if pid == nil || forceRefresh {
                cached = resolved
                cachedAt = now
            }
            return resolved
        }
        return cached
    }

    private func resolve(forPID pid: pid_t) -> CGDirectDisplayID? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        // The list is front-to-back, so the first normal-layer window of the app is its frontmost.
        let window = windows.first {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
        }
        if let boundsDict = window?[kCGWindowBounds as String] as? NSDictionary,
           let frame = CGRect(dictionaryRepresentation: boundsDict),
           let best = displayIDs.max(by: { overlap(frame, $0) < overlap(frame, $1) }),
           overlap(frame, best) > 0 {
            return best
        }
        let mouse = CGEvent(source: nil)?.location ?? .zero
        return displayIDs.first { CGDisplayBounds($0).contains(mouse) } ?? displayIDs.first
    }

    private func overlap(_ frame: CGRect, _ displayID: CGDirectDisplayID) -> CGFloat {
        let visible = frame.intersection(CGDisplayBounds(displayID))
        return visible.isNull ? 0 : visible.width * visible.height
    }
}
