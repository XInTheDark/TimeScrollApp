import AppKit

@MainActor
extension TimelineBarNSView {
    /// Like the Warp point marks, positions are cached until the layout or the matches change.
    func searchMarks() -> TimelineSearchMarks {
        guard !searchMarkPoints.isEmpty, let model, !model.metas.isEmpty else { return .empty }
        let key = WarpMarksCacheKey(revision: layoutRevision, pointsRevision: searchMarksRevision,
                                    msPerPoint: layout.msPerPoint, isCompressed: layout.isCompressed)
        if let cached = searchMarksCache, cached.key == key { return cached.marks }
        let marks = TimelineSearchMarks(marks: searchMarkPoints, loaded: model.minTimeMs...max(model.minTimeMs, model.maxTimeMs),
                                        x: { self.timelineX(for: $0) })
        searchMarksCache = (key, marks)
        return marks
    }

    func drawSearchMarks() {
        let rows = trackLayout
        let top = (rows.screenRect ?? rows.audioRect).map(\.minY) ?? 0
        searchMarks().draw(in: visibleRect, top: top, height: bounds.height, selected: selectedSearchRow)
    }

    func drawSegments(model m: TimelineModel, in rect: NSRect) {
        let trackLayout = TimelineTrackLayout(in: rect,
                                              visibleCaptureKinds: visibleCaptureKinds,
                                              showsSessions: showsSessions,
                                              screenLaneCount: activeDisplayLaneCount)
        if let audioRect = trackLayout.audioRect, visibleCaptureKinds.contains(.audio) {
            TimelineAudioLaneRenderer.draw(spans: audioSpans, in: audioRect,
                                           x: { self.timelineX(for: $0) },
                                           endMs: { m.resolvedEndMs(for: $0) },
                                           needsToDraw: { self.needsToDraw($0) },
                                           onWaveformLoaded: { [weak self] in self?.needsDisplay = true })
        }

        guard visibleCaptureKinds.contains(.screen), let row = trackLayout.screenRect else { return }
        if m.isAllDisplaysMode && m.displayLanes.count > 1 {
            let lanes = screenLaneBlocks(model: m)
            let laneRects = TimelineDisplayLanePlanner.laneRects(in: row, laneCount: lanes.count)
            for (lane, laneRect) in zip(lanes, laneRects) {
                let bgRect = NSRect(x: visibleRect.minX, y: laneRect.minY, width: visibleRect.width, height: laneRect.height)
                if needsToDraw(bgRect) {
                    let bgRadius = min(4, laneRect.height / 2)
                    NSColor.quaternaryLabelColor.withAlphaComponent(0.08).setFill()
                    NSBezierPath(roundedRect: bgRect, xRadius: bgRadius, yRadius: bgRadius).fill()
                }
                drawScreenBlocks(lane.blocks, in: laneRect, maxCornerRadius: min(4, laneRect.height / 2))
            }
            return
        }

        let blocks = screenBlocks(model: m)
        drawScreenBlocks(blocks, in: row, maxCornerRadius: 6)
    }

    private func drawScreenBlocks(_ blocks: [TimelineScreenBlock], in row: NSRect, maxCornerRadius: CGFloat) {
        var index = TimelineScreenBlockPlanner.firstIndex(endingAtOrAfter: visibleRect.minX - 1, in: blocks)
        while index < blocks.count, blocks[index].x0 <= visibleRect.maxX + 1 {
            let block = blocks[index]
            index += 1
            let w = block.width
            let r = NSRect(x: block.x0, y: row.minY, width: w, height: row.height)
            guard needsToDraw(r.insetBy(dx: -1, dy: -1)) else { continue }
            let radius = min(maxCornerRadius, w / 2)
            let segmentPath = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
            AppColor.color(for: block.appBundleId).setFill()
            segmentPath.fill()
            if w >= TimelineScreenBlockPlanner.minWidth {
                NSColor.separatorColor.withAlphaComponent(0.16).setStroke()
                segmentPath.lineWidth = 1
                segmentPath.stroke()
            }

            guard row.height >= 16, w >= 18, let bundleId = block.appBundleId else {
                continue
            }

            // Only redraw when an icon actually arrives; redrawing on a failed lookup would
            // retry it on every pass and spin the CPU.
            if AppIconCache.shared.needsLoad(for: bundleId) {
                AppIconCache.shared.loadIconAsync(for: bundleId) { [weak self] icon in
                    guard icon != nil else { return }
                    self?.needsDisplay = true
                }
            }

            guard let icon = AppIconCache.shared.cachedIcon(for: bundleId) else {
                continue
            }

            let iconSize = min(row.height - 4, 14)
            guard iconSize >= 10 else { continue }
            let iconX = min(r.maxX - iconSize - 3, r.minX + 4)
            guard iconX >= r.minX + 2 else { continue }

            let backgroundRect = NSRect(x: iconX - 1.5,
                                        y: r.midY - iconSize/2 - 1.5,
                                        width: iconSize + 3,
                                        height: iconSize + 3)
            let iconRect = NSRect(x: iconX,
                                  y: r.midY - iconSize / 2,
                                  width: iconSize,
                                  height: iconSize)
            NSColor.windowBackgroundColor.withAlphaComponent(0.72).setFill()
            NSBezierPath(roundedRect: backgroundRect, xRadius: 4, yRadius: 4).fill()
            icon.draw(in: iconRect,
                      from: .zero,
                      operation: .sourceOver,
                      fraction: 0.96,
                      respectFlipped: true,
                      hints: nil)
        }
    }

    /// Cached per-display block plans for stacked `All` mode lanes.
    func screenLaneBlocks(model m: TimelineModel) -> [ScreenLaneBlocks] {
        let key = ScreenBlockCacheKey(revision: layoutRevision,
                                      segmentsRevision: m.segmentsRevision,
                                      segmentCount: m.displayLanes.count,
                                      msPerPoint: layout.msPerPoint,
                                      isCompressed: layout.isCompressed)
        if let cached = screenLaneBlocksCache, cached.key == key { return cached.lanes }
        let planned = m.displayLanes.map { lane in
            let spans = lane.segments.map {
                TimelineScreenBlockPlanner.Span(x0: self.timelineX(for: $0.startMs),
                                                x1: self.timelineX(for: $0.endMs),
                                                appBundleId: $0.appBundleId)
            }
            let blocks = TimelineScreenBlockPlanner.plan(spans: spans, fillsGaps: layout.isCompressed)
            return ScreenLaneBlocks(displayKey: lane.display.key, label: lane.label, blocks: blocks)
        }
        screenLaneBlocksCache = (key, planned)
        return planned
    }

    /// Planning walks every screen segment, so it is cached until the segments or the layout change.
    func screenBlocks(model m: TimelineModel) -> [TimelineScreenBlock] {
        let key = ScreenBlockCacheKey(revision: layoutRevision,
                                      segmentsRevision: m.segmentsRevision,
                                      segmentCount: m.segments.count,
                                      msPerPoint: layout.msPerPoint, isCompressed: layout.isCompressed)
        if let cached = screenBlockCache, cached.key == key { return cached.blocks }
        let spans = m.segments.lazy.filter { $0.captureKind == .screen }.map {
            TimelineScreenBlockPlanner.Span(x0: self.timelineX(for: $0.startMs),
                                            x1: self.timelineX(for: $0.endMs),
                                            appBundleId: $0.appBundleId)
        }
        let blocks = TimelineScreenBlockPlanner.plan(spans: Array(spans), fillsGaps: layout.isCompressed)
        screenBlockCache = (key, blocks)
        return blocks
    }

    func drawWarpPoints() {
        guard showsWarpPoints, !warpPoints.isEmpty else { return }
        let rows = trackLayout
        let bottom = (rows.audioRect ?? rows.screenRect).map(\.maxY) ?? bounds.maxY
        warpMarks().draw(in: visibleRect, linesTo: bottom)
    }

    /// Positions follow the axis, so they are cached until the layout or the points change. Their
    /// tooltips are rebuilt with them.
    func warpMarks() -> TimelineWarpPointMarks {
        guard showsWarpPoints else { return .empty }
        let key = WarpMarksCacheKey(revision: layoutRevision, pointsRevision: warpPointsRevision,
                                    msPerPoint: layout.msPerPoint, isCompressed: layout.isCompressed)
        if let cached = warpMarksCache, cached.key == key { return cached.marks }
        let marks = TimelineWarpPointMarks(points: warpPoints, x: { self.timelineX(for: $0) })
        warpMarksCache = (key, marks)
        removeAllToolTips()
        for index in marks.xs.indices { addToolTip(marks.headRect(at: index), owner: self, userData: nil) }
        return marks
    }

    func drawSessionBands(model m: TimelineModel) {
        guard let row = trackLayout.sessionRect, !sessions.isEmpty else { return }
        let selectedIndex = m.selected.flatMap { TimelineSessionBandPlanner.sessionIndex(containing: $0.startedAtMs, in: sessions) }
        TimelineSessionBandRenderer.draw(bands: sessionBands(), selectedIndex: selectedIndex, in: row,
                                         visibleRect: visibleRect, needsToDraw: { needsToDraw($0) })
    }

    /// Planning measures every label, so it is cached until the sessions or the layout change.
    func sessionBands() -> [TimelineSessionBand] {
        let key = SessionBandCacheKey(revision: layoutRevision, sessionsRevision: sessionsRevision,
                                      msPerPoint: layout.msPerPoint, isCompressed: layout.isCompressed)
        if let cached = sessionBandCache, cached.key == key { return cached.bands }
        if sessionLabelWidths.count > 20_000 { sessionLabelWidths.removeAll(keepingCapacity: true) }
        let bands = TimelineSessionBandPlanner.plan(sessions: sessions, x: { self.timelineX(for: $0) },
                                                    fillsGaps: layout.isCompressed,
                                                    labelWidth: { text in
            if let width = self.sessionLabelWidths[text] { return width }
            let width = TimelineSessionBandRenderer.labelWidth(text)
            self.sessionLabelWidths[text] = width
            return width
        })
        sessionBandCache = (key, bands)
        return bands
    }

    func session(at point: NSPoint) -> ActivitySession? {
        guard let row = trackLayout.sessionRect, row.insetBy(dx: 0, dy: -2).contains(point),
              let band = TimelineSessionBandPlanner.band(at: point.x, in: sessionBands()) else { return nil }
        return sessions[band.sessionIndex]
    }

    func drawSelection(model m: TimelineModel, in rect: NSRect) {
        guard let s = m.selected else { return }
        let xSel = timelineX(for: s.startedAtMs)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: xSel, y: rect.minY))
        path.line(to: NSPoint(x: xSel, y: rect.maxY))
        NSColor.labelColor.withAlphaComponent(0.6).setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }

    func drawPlaybackCursor(model m: TimelineModel, in rect: NSRect) {
        guard let playbackTimeMs = m.playbackTimeMs else { return }
        let x = timelineX(for: playbackTimeMs)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: x, y: rect.minY))
        path.line(to: NSPoint(x: x, y: rect.maxY))
        NSColor.controlAccentColor.withAlphaComponent(0.9).setStroke()
        path.lineWidth = 2
        path.stroke()
    }
}

extension TimelineBarNSView: NSViewToolTipOwner {
    /// A Warp point's note, shown when hovering its marker.
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let mark = warpMarks().hit(point) else { return "" }
        return mark.note.isEmpty ? "Warp point" : mark.note
    }
}
