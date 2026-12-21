import Combine
import AppKit

/// The timeline bar. This file holds its state and the draw pass; drawing, ticks, mouse handling
/// and the context menu are in the `TimelineBarNSView+…` files.
@MainActor
final class TimelineBarNSView: NSView {
    weak var model: TimelineModel?
    var isCompressed: Bool = true
    var visibleCaptureKinds: Set<CaptureKind> = Set(CaptureKind.allCases)
    var onJump: ((Int64, CaptureKind?, String?) -> Void)?
    var onFocusDisplay: ((String) -> Void)?

    var tracking: NSTrackingArea?
    let hoverPreview = TimelineHoverPreviewController()
    var layout = TimelineAxisLayout.empty
    private weak var layoutModel: TimelineModel?
    var layoutRevision: UInt64?
    struct TickCacheKey: Equatable {
        let revision: UInt64?
        let msPerPoint: Double
        let width: CGFloat
    }
    var tickCache: (key: TickCacheKey, ticks: [TimelineTick])?
    struct ScreenBlockCacheKey: Equatable {
        let revision: UInt64?
        let segmentsRevision: UInt64
        let segmentCount: Int
        let msPerPoint: Double
        let isCompressed: Bool
    }
    var screenBlockCache: (key: ScreenBlockCacheKey, blocks: [TimelineScreenBlock])?
    struct ScreenLaneBlocks {
        let displayKey: String
        let label: String
        let blocks: [TimelineScreenBlock]
    }
    var screenLaneBlocksCache: (key: ScreenBlockCacheKey, lanes: [ScreenLaneBlocks])?
    var audioSpans: [TimelineAudioSpan] = []
    private(set) var showsSessions = false
    var sessions: [ActivitySession] = []
    var sessionsRevision: UInt64 = 0
    struct SessionBandCacheKey: Equatable {
        let revision: UInt64?
        let sessionsRevision: UInt64
        let msPerPoint: Double
        let isCompressed: Bool
    }
    var sessionBandCache: (key: SessionBandCacheKey, bands: [TimelineSessionBand])?
    /// Label widths do not change with zoom, so replanning while pinching measures only new text.
    var sessionLabelWidths: [String: CGFloat] = [:]
    var warpPoints: [TimeWarpPointNote] = []
    var warpPointsRevision: UInt64 = 0
    var showsWarpPoints = false
    struct WarpMarksCacheKey: Equatable {
        let revision: UInt64?
        let pointsRevision: UInt64
        let msPerPoint: Double
        let isCompressed: Bool
    }
    var warpMarksCache: (key: WarpMarksCacheKey, marks: TimelineWarpPointMarks)?
    /// A click on the session band fits the session; the drag that may follow must not scrub.
    var isPressingSessionBand = false
    /// Set by pinch-zoom so the container keeps the time under the cursor in place.
    var zoomAnchor: (timeMs: Int64, viewportX: CGFloat)?
    var scrubCaptureKind: CaptureKind?
    var scrubDisplayKey: String?
    var scrubTimeMs: Int64?
    /// Observed directly, so a drag redraws only this view.
    var rangeSelection: TimelineRangeSelection? {
        didSet {
            guard rangeSelection !== oldValue else { return }
            rangeSelectionObserver = rangeSelection?.objectWillChange.sink { [weak self] _ in
                guard let self else { return }
                self.needsDisplay = true
                self.window?.invalidateCursorRects(for: self)
            }
        }
    }
    private var rangeSelectionObserver: AnyCancellable?
    var rangeDrag: TimelineRangeDrag?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func requiredContentWidth() -> CGFloat {
        layout.contentWidth
    }

    func setSessions(_ sessions: [ActivitySession], revision: UInt64, shown: Bool) {
        guard revision != sessionsRevision || shown != showsSessions else { return }
        self.sessions = sessions
        sessionsRevision = revision
        showsSessions = shown
        needsDisplay = true
    }

    func setWarpPoints(_ points: [TimeWarpPointNote], revision: UInt64, shown: Bool) {
        guard revision != warpPointsRevision || shown != showsWarpPoints else { return }
        warpPoints = points
        warpPointsRevision = revision
        showsWarpPoints = shown
        needsDisplay = true
    }

    var searchMarkPoints: [TimelineSearchMarks.Mark] = []
    var searchMarksRevision: UInt64 = 0
    var selectedSearchRow: String?
    var searchMarksCache: (key: WarpMarksCacheKey, marks: TimelineSearchMarks)?
    var onSearchMark: ((TimelineSearchMarks.Mark) -> Void)?

    func setSearchMarks(_ marks: [TimelineSearchMarks.Mark], revision: UInt64, selectedRow: String?) {
        guard revision != searchMarksRevision || selectedRow != selectedSearchRow else { return }
        searchMarkPoints = marks
        searchMarksRevision = revision
        selectedSearchRow = selectedRow
        needsDisplay = true
    }

    var activeDisplayLaneCount: Int {
        guard let model, model.isAllDisplaysMode, model.displayLanes.count > 1 else { return 1 }
        return model.displayLanes.count
    }

    var trackLayout: TimelineTrackLayout {
        TimelineTrackLayout(in: bounds,
                            visibleCaptureKinds: visibleCaptureKinds,
                            showsSessions: showsSessions,
                            screenLaneCount: activeDisplayLaneCount)
    }

    func refreshLayout() {
        if layoutModel === model,
           layoutRevision == model?.dataRevision,
           layout.isCompressed == isCompressed,
           layout.msPerPoint == max(1, model?.msPerPoint ?? 1) { return }
        if layoutModel !== model || layoutRevision != model?.dataRevision {
            audioSpans = model.map { model in
                TimelineAudioLaneRenderer.mergeSpans(from: model.metas.filter { $0.captureKind == .audio }
                    .sorted { $0.startedAtMs < $1.startedAtMs }, endMs: { model.resolvedEndMs(for: $0) })
            } ?? []
        }
        layout = TimelineAxisLayout(model: model, isCompressed: isCompressed)
        layoutModel = model
        layoutRevision = model?.dataRevision
    }

    func timelineX(for timeMs: Int64) -> CGFloat {
        layout.x(for: timeMs)
    }

    func timelineTime(atX x: CGFloat) -> Int64 {
        layout.time(atX: x)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let m = model else { return }
        refreshLayout()
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()

        drawTicks(model: m, in: bounds)
        drawSessionBands(model: m)
        drawSegments(model: m, in: bounds)
        drawWarpPoints()
        drawSearchMarks()
        drawSelection(model: m, in: bounds)
        drawPlaybackCursor(model: m, in: bounds)
        if let edges = rangeEdges {
            TimelineRangeRenderer.draw(lowerX: edges.lower, upperX: edges.upper, in: bounds)
        }
    }

    /// Where the selected range's edges are, if any of it falls within the loaded rows.
    var rangeEdges: (lower: CGFloat, upper: CGFloat)? {
        guard let model, !model.metas.isEmpty, let range = rangeSelection?.range,
              range.toMs > model.minTimeMs, range.fromMs <= model.maxTimeMs else { return nil }
        return (timelineX(for: range.fromMs), timelineX(for: range.toMs))
    }

    override func resetCursorRects() {
        guard rangeSelection?.isActive == true else { return }
        addCursorRect(bounds, cursor: .crosshair)
        guard let edges = rangeEdges else { return }
        for x in [edges.lower, edges.upper] {
            let tolerance = TimelineRangeDrag.edgeTolerance
            addCursorRect(NSRect(x: x - tolerance, y: bounds.minY, width: tolerance * 2, height: bounds.height), cursor: .resizeLeftRight)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        // Leaving the window (e.g. hidden on vault lock) must not leave a preview open.
        if newWindow == nil { dismissHoverPopover() }
        super.viewWillMove(toWindow: newWindow)
    }

    func dismissHoverPopover() {
        hoverPreview.dismiss()
    }
}
