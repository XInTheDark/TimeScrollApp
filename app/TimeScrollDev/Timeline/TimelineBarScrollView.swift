import AppKit

final class TimelineBarScrollView: NSScrollView {
    var invertScrollDirection: Bool = false

    override func reflectScrolledClipView(_ cView: NSClipView) {
        super.reflectScrolledClipView(cView)
        // The hover popover is anchored in document coordinates and would travel with the content.
        (documentView as? TimelineBarNSView)?.dismissHoverPopover()
    }

    override func scrollWheel(with event: NSEvent) {
        // Option/Command + scroll zooms, like pinching (matches the snapshot view).
        if event.modifierFlags.contains(.option) || event.modifierFlags.contains(.command),
           let doc = documentView as? TimelineBarNSView {
            // Trackpad inertia would keep zooming after the fingers lift.
            guard event.momentumPhase.isEmpty else { return }
            // Mouse wheels report lines, trackpads report points.
            let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 10)
            doc.zoom(by: 1 + delta / 100, at: event.locationInWindow)
            return
        }
        guard let documentView else {
            super.scrollWheel(with: event)
            return
        }

        let horizontalDelta = effectiveHorizontalDelta(for: event)
        guard abs(horizontalDelta) > 0.01 else {
            super.scrollWheel(with: event)
            return
        }

        let clipView = contentView
        let visibleWidth = clipView.bounds.width
        let maxX = max(0, documentView.bounds.width - visibleWidth)
        guard maxX > 0 else {
            super.scrollWheel(with: event)
            return
        }

        let currentX = clipView.bounds.origin.x
        let targetX = min(max(0, currentX + horizontalDelta), maxX)
        guard abs(targetX - currentX) > 0.01 else { return }

        clipView.scroll(to: NSPoint(x: targetX, y: 0))
        reflectScrolledClipView(clipView)
    }

    private func effectiveHorizontalDelta(for event: NSEvent) -> CGFloat {
        let horizontalDelta = event.scrollingDeltaX
        let verticalDelta = event.scrollingDeltaY
        let resolvedDelta: CGFloat

        if abs(horizontalDelta) > max(0.01, abs(verticalDelta)) {
            resolvedDelta = horizontalDelta
        } else {
            guard abs(verticalDelta) > 0.01 else { return horizontalDelta }

            let isDirectionInverted =
                event.isDirectionInvertedFromDevice ||
                Self.shouldFallbackToGlobalScrollDirection(for: event)
            let physicalVerticalDelta = isDirectionInverted ? -verticalDelta : verticalDelta
            resolvedDelta = -physicalVerticalDelta
        }

        return invertScrollDirection ? -resolvedDelta : resolvedDelta
    }

    private static func shouldFallbackToGlobalScrollDirection(for event: NSEvent) -> Bool {
        guard !event.hasPreciseScrollingDeltas, !event.isDirectionInvertedFromDevice else {
            return false
        }

        guard let domain = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain) else {
            return false
        }

        if let boolValue = domain["com.apple.swipescrolldirection"] as? Bool {
            return boolValue
        }
        if let numberValue = domain["com.apple.swipescrolldirection"] as? NSNumber {
            return numberValue.boolValue
        }
        return false
    }
}
