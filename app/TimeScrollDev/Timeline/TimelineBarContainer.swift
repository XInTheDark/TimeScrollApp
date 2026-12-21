import SwiftUI
import AppKit

struct TimelineBarContainer: NSViewRepresentable {
    @ObservedObject var model: TimelineModel
    let isCompressed: Bool
    let invertScrollDirection: Bool
    let visibleCaptureKinds: Set<CaptureKind>
    var showsSessions: Bool = false
    var sessions: [ActivitySession] = []
    var sessionsRevision: UInt64 = 0
    var showsWarpPoints: Bool = false
    var warpPoints: [TimeWarpPointNote] = []
    var warpPointsRevision: UInt64 = 0
    var searchMarks: [TimelineSearchMarks.Mark] = []
    var searchMarksRevision: UInt64 = 0
    var selectedSearchRow: String? = nil
    var onSearchMark: ((TimelineSearchMarks.Mark) -> Void)? = nil
    var rangeSelection: TimelineRangeSelection? = nil
    var onFocusDisplay: ((String) -> Void)? = nil
    let onJump: (Int64, CaptureKind?, String?) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = TimelineBarScrollView()
        scroll.invertScrollDirection = invertScrollDirection
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = false
        scroll.drawsBackground = false
        let doc = TimelineBarNSView()
        doc.model = model
        doc.isCompressed = isCompressed
        doc.visibleCaptureKinds = visibleCaptureKinds
        doc.setSessions(sessions, revision: sessionsRevision, shown: showsSessions)
        doc.setWarpPoints(warpPoints, revision: warpPointsRevision, shown: showsWarpPoints)
        doc.setSearchMarks(searchMarks, revision: searchMarksRevision, selectedRow: selectedSearchRow)
        doc.onSearchMark = onSearchMark
        doc.onFocusDisplay = onFocusDisplay
        doc.rangeSelection = rangeSelection
        doc.refreshLayout()
        doc.onJump = onJump
        doc.onFocusDisplay = onFocusDisplay
        doc.setFrameSize(NSSize(width: max(600, doc.requiredContentWidth()), height: timelineContentHeight(for: scroll.bounds.height)))
        scroll.documentView = doc
        context.coordinator.observeScrolling(of: scroll, model: model)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let doc = scroll.documentView as? TimelineBarNSView else { return }
        (scroll as? TimelineBarScrollView)?.invertScrollDirection = invertScrollDirection
        // Time at the left edge before relayout, so prepending older pages does not move the view.
        let leftEdgeTimeMs = doc.timelineTime(atX: scroll.contentView.bounds.minX)
        doc.model = model
        doc.isCompressed = isCompressed
        doc.visibleCaptureKinds = visibleCaptureKinds
        doc.setSessions(sessions, revision: sessionsRevision, shown: showsSessions)
        doc.setWarpPoints(warpPoints, revision: warpPointsRevision, shown: showsWarpPoints)
        doc.setSearchMarks(searchMarks, revision: searchMarksRevision, selectedRow: selectedSearchRow)
        doc.onSearchMark = onSearchMark
        doc.onFocusDisplay = onFocusDisplay
        doc.rangeSelection = rangeSelection
        doc.refreshLayout()
        let contentWidth = max(scroll.bounds.width, doc.requiredContentWidth())
        doc.setFrameSize(NSSize(width: contentWidth, height: timelineContentHeight(for: scroll.bounds.height)))
        doc.needsDisplay = true
        if let previousMin = context.coordinator.lastMinTimeMs,
           model.minTimeMs < previousMin,
           context.coordinator.lastSelectedId == model.selected?.id {
            scroll.contentView.scroll(to: NSPoint(x: max(0, doc.timelineX(for: leftEdgeTimeMs)), y: 0))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        context.coordinator.lastMinTimeMs = model.minTimeMs
        let compressionChanged = context.coordinator.lastCompressedState != isCompressed
        context.coordinator.lastCompressedState = isCompressed

        if context.coordinator.shouldScrollToEndIfNeeded {
            Self.scrollToRightEnd(scroll)
            context.coordinator.shouldScrollToEndIfNeeded = false
        }

        // Keep the selected snapshot visible: re-center only when it is off-screen,
        // so clicking or scrubbing never moves the timeline under the cursor.
        if let sel = model.selected {
            if context.coordinator.lastSelectedId != sel.id {
                context.coordinator.lastSelectedId = sel.id
                let xSel = doc.timelineX(for: sel.startedAtMs)
                let vis = scroll.contentView.bounds
                let targetX = max(0, min(doc.bounds.width - vis.width, xSel - vis.width/2))
                if !vis.insetBy(dx: 24, dy: 0).contains(NSPoint(x: xSel, y: vis.midY)) {
                    scroll.contentView.scroll(to: NSPoint(x: targetX, y: 0))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            }
        } else {
            context.coordinator.lastSelectedId = nil
        }

        // If zoom level changed, keep the pinch point fixed, or re-center around the current snapshot
        if context.coordinator.lastMsPerPoint != model.msPerPoint || compressionChanged {
            context.coordinator.lastMsPerPoint = model.msPerPoint
            if let anchor = doc.zoomAnchor {
                let vis = scroll.contentView.bounds
                let targetX = max(0, min(doc.bounds.width - vis.width, doc.timelineX(for: anchor.timeMs) - anchor.viewportX))
                scroll.contentView.scroll(to: NSPoint(x: targetX, y: 0))
                scroll.reflectScrolledClipView(scroll.contentView)
            } else if let sel = model.selected {
                let xSel = doc.timelineX(for: sel.startedAtMs)
                let vis = scroll.contentView.bounds
                let targetX = max(0, min(doc.bounds.width - vis.width, xSel - vis.width/2))
                scroll.contentView.scroll(to: NSPoint(x: targetX, y: 0))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }

        doc.zoomAnchor = nil

        // Handle explicit jump-to-end requests
        if context.coordinator.lastJumpToken != model.jumpToEndToken {
            context.coordinator.lastJumpToken = model.jumpToEndToken
            Self.scrollToRightEnd(scroll)
        }
    }

    static func scrollToRightEnd(_ scroll: NSScrollView) {
        guard let doc = scroll.documentView else { return }
        let x = max(0, doc.bounds.width - scroll.contentView.bounds.width)
        scroll.contentView.scroll(to: NSPoint(x: x, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func timelineContentHeight(for viewportHeight: CGFloat) -> CGFloat {
        let baseHeight: CGFloat = visibleCaptureKinds.contains(.screen) && visibleCaptureKinds.contains(.audio) ? 92 : 80
        return max(viewportHeight, baseHeight)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    @MainActor
    final class Coordinator {
        var shouldScrollToEndIfNeeded = true
        var lastSelectedId: Int64? = nil
        var lastJumpToken: Int = 0
        var lastMsPerPoint: Double = .nan
        var lastCompressedState: Bool? = nil
        var lastMinTimeMs: Int64? = nil
        private var boundsObserver: NSObjectProtocol?

        /// Requests older rows once the user scrolls within one viewport of the oldest loaded row.
        func observeScrolling(of scroll: NSScrollView, model: TimelineModel) {
            let clip = scroll.contentView
            clip.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                                                    object: clip,
                                                                    queue: .main) { [weak model, weak clip] _ in
                MainActor.assumeIsolated {
                    guard let model, let clip, clip.bounds.minX < clip.bounds.width else { return }
                    model.loadOlderIfNeeded()
                }
            }
        }

        deinit {
            if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
        }
    }
}
