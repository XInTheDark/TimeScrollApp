import AppKit

/// The rows of the timeline bar: where the session band, screen row and audio row sit.
struct TimelineTrackLayout {
    private static let sessionBandY: CGFloat = 32
    private static let sessionBandGap: CGFloat = 3

    let screenRect: NSRect?
    let audioRect: NSRect?
    /// Nil unless sessions are shown and the rows still fit below the band at their compact sizes.
    let sessionRect: NSRect?

    init(in bounds: NSRect,
         visibleCaptureKinds: Set<CaptureKind>,
         showsSessions: Bool = false,
         screenLaneCount: Int = 1) {
        let bottomInset: CGFloat = 12
        let hasScreen = visibleCaptureKinds.contains(.screen)
        let hasAudio = visibleCaptureKinds.contains(.audio)
        let clampedLanes = max(1, screenLaneCount)
        // With the band, rows may shrink a little so it fits at the default timeline height.
        let bandTopInset = Self.sessionBandY + TimelineSessionBandRenderer.height + Self.sessionBandGap
        let compactRows = (hasScreen ? 18 : 0) + (hasAudio ? 14 : 0) + (hasScreen && hasAudio ? 5 : 0) as CGFloat
        let showsBand = showsSessions && bounds.height - bandTopInset - bottomInset >= compactRows
        let topInset: CGFloat = showsBand ? bandTopInset : 34
        let screenMin: CGFloat = showsBand ? 18 : 20
        let audioMin: CGFloat = showsBand ? 14 : 16
        let usableHeight = max(24, bounds.height - topInset - bottomInset)
        let rowSpacing: CGFloat = hasScreen && hasAudio ? (showsBand ? 5 : 8) : 0
        let screenHeight: CGFloat = {
            guard hasScreen else { return 0 }
            if clampedLanes > 1 {
                let preferred = CGFloat(clampedLanes) * 14 + CGFloat(clampedLanes - 1) * TimelineDisplayLanePlanner.laneSpacing
                if hasAudio {
                    let maxAllowed = max(screenMin, usableHeight - audioMin - rowSpacing)
                    return min(maxAllowed, min(48, max(screenMin, preferred)))
                }
                return min(usableHeight, min(56, max(screenMin + 2, preferred)))
            }
            if hasAudio {
                return min(28, max(screenMin, usableHeight * 0.38))
            }
            return min(30, max(screenMin + 2, usableHeight * 0.58))
        }()
        let audioHeight: CGFloat = {
            guard hasAudio else { return 0 }
            if hasScreen {
                let maxAllowed = max(audioMin, usableHeight - screenHeight - rowSpacing)
                return min(maxAllowed, min(24, max(audioMin, screenHeight * 0.8)))
            }
            return min(24, max(audioMin, usableHeight * 0.42))
        }()
        let totalHeight =
            (hasScreen ? screenHeight : 0)
            + (hasAudio ? audioHeight : 0)
            + rowSpacing
        let availableHeight = max(totalHeight, bounds.height - topInset - bottomInset)
        var currentY = topInset + max(0, (availableHeight - totalHeight) / 2)
        // The band sits right on top of the first row, wherever the rows end up centered.
        sessionRect = showsBand
            ? NSRect(x: bounds.minX, y: currentY - Self.sessionBandGap - TimelineSessionBandRenderer.height,
                     width: bounds.width, height: TimelineSessionBandRenderer.height)
            : nil

        if hasScreen {
            screenRect = NSRect(x: bounds.minX, y: currentY, width: bounds.width, height: screenHeight)
            currentY += screenHeight + rowSpacing
        } else {
            screenRect = nil
        }

        if hasAudio {
            audioRect = NSRect(x: bounds.minX, y: currentY, width: bounds.width, height: audioHeight)
        } else {
            audioRect = nil
        }
    }

    func preferredCaptureKind(at point: NSPoint) -> CaptureKind? {
        if let screenRect, screenRect.insetBy(dx: 0, dy: -6).contains(point) {
            return .screen
        }
        if let audioRect, audioRect.insetBy(dx: 0, dy: -6).contains(point) {
            return .audio
        }

        let distances: [(CaptureKind, CGFloat)] = [
            screenRect.map { (.screen, abs($0.midY - point.y)) },
            audioRect.map { (.audio, abs($0.midY - point.y)) }
        ].compactMap { $0 }

        return distances.min(by: { $0.1 < $1.1 })?.0
    }
}
