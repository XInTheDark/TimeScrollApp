import AppKit

@MainActor
extension TimelineBarNSView {
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let options: NSTrackingArea.Options = [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect]
        tracking = NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil)
        addTrackingArea(tracking!)
    }

    override func mouseMoved(with event: NSEvent) {
        guard model != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        let t = timeAt(x: p.x)
        let hoveredSession = showsSessions ? session(at: p) : nil
        // Over a session the preview is the screen snapshot under the cursor, plus the session's summary.
        let preferredCaptureKind = hoveredSession == nil ? trackLayout.preferredCaptureKind(at: p) : .screen
        hoverPreview.setSession(hoveredSession)

        if let idx = nearestMetaIndex(to: t, preferredCaptureKind: preferredCaptureKind),
           let m = model,
           m.metas.indices.contains(idx) {
            let laneKey = displayKey(at: p)
            if m.isAllDisplaysMode,
               preferredCaptureKind == .screen || (preferredCaptureKind == nil && m.metas[idx].captureKind == .screen) {
                let momentMs = m.metas[idx].startedAtMs
                let frames = m.displayIndex.activeFrames(at: momentMs, selectedIndex: idx, metas: m.metas)
                if frames.count > 1 {
                    hoverPreview.hoverMultiDisplay(frames: frames,
                                                   at: p,
                                                   in: self,
                                                   timeMs: momentMs,
                                                   highlightedDisplayKey: laneKey) { [weak self] in
                        guard let m = self?.model, m.metas.indices.contains(idx) else { return [] }
                        return m.displayIndex.activeFrames(at: m.metas[idx].startedAtMs, selectedIndex: idx, metas: m.metas)
                    }
                    return
                }
            }
            hoverPreview.hover(index: idx, at: p, in: self, displayName: { [weak self] meta in
                guard let m = self?.model, m.displayIndex.hasMultipleDisplays else { return nil }
                return m.displayLabel(for: meta.displayKey)
            }) { [weak self] index in
                // The debounced load can run after a live refresh replaced `metas`.
                guard let metas = self?.model?.metas, metas.indices.contains(index) else { return nil }
                return metas[index]
            }
        } else {
            hoverPreview.close()
        }
    }

    override func mouseExited(with event: NSEvent) {
        cancelTimelineHoverPreview()
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, at: event.locationInWindow)
    }

    /// Zooms around the time under `windowPoint`; `factor` > 1 zooms in.
    func zoom(by factor: CGFloat, at windowPoint: NSPoint) {
        guard let model, let clip = enclosingScrollView?.contentView else { return }
        let x = convert(windowPoint, from: nil).x
        zoomAnchor = (timeAt(x: x), x - clip.bounds.minX)
        let scale = max(0.1, factor)
        model.msPerPoint = min(max(model.msPerPoint / scale, TimelineModel.minMsPerPoint), TimelineModel.maxMsPerPoint)
    }

    // Click or drag scrubs: the selection follows the cursor. Panning is done with the
    // scroll wheel / trackpad. Handled per event (not in a tracking loop) so the
    // main snapshot view keeps updating while dragging.
    override func mouseDown(with event: NSEvent) {
        guard model != nil else { return }
        window?.makeFirstResponder(self)
        cancelTimelineHoverPreview()
        let point = convert(event.locationInWindow, from: nil)
        isPressingSessionBand = false
        if let selection = rangeSelection, selection.isActive {
            let edges = rangeEdges
            rangeDrag = TimelineRangeDrag(x: point.x, timeMs: timeAt(x: point.x), current: selection.range,
                                          lowerX: edges?.lower, upperX: edges?.upper)
            return
        }
        if let mark = warpMarks().hit(point) {
            // A Warp point is there to warp back to: show that moment, with its saved windows or,
            // for a point without them, its Time Warp.
            isPressingSessionBand = true
            onJump?(mark.timeMs, .screen, nil)
            if mark.hasWorkspace {
                TimeWarpPointsWindowController.shared.present(timeMs: mark.timeMs)
            } else {
                TimeWarpWindowController.shared.present(momentMs: mark.timeMs)
            }
            return
        }
        if let mark = searchMarks().hit(point, height: bounds.height) {
            isPressingSessionBand = true
            onSearchMark?(mark)
            return
        }
        if showsSessions, let session = session(at: point) {
            isPressingSessionBand = true
            fit(session)
            return
        }
        scrubCaptureKind = trackLayout.preferredCaptureKind(at: point)
        scrubDisplayKey = displayKey(at: point)
        scrubTimeMs = nil
        scrub(toX: point.x)
        if event.clickCount == 2, let laneKey = scrubDisplayKey, model?.isAllDisplaysMode == true {
            onFocusDisplay?(laneKey)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if rangeDrag != nil {
            _ = autoscroll(with: event)
            let x = min(max(visibleRect.minX, convert(event.locationInWindow, from: nil).x), visibleRect.maxX)
            if let range = rangeDrag?.update(x: x, timeMs: timeAt(x: x)) { rangeSelection?.select(range) }
            return
        }
        guard model != nil, !isPressingSessionBand else { return }
        _ = autoscroll(with: event)
        let point = convert(event.locationInWindow, from: nil)
        if let laneKey = displayKey(at: point) {
            scrubDisplayKey = laneKey
        }
        scrub(toX: point.x)
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag = rangeDrag else { return }
        rangeDrag = nil
        guard !drag.moved else { return }
        // While selecting, a click on a session selects it; anywhere else it still moves the viewer.
        let point = convert(event.locationInWindow, from: nil)
        if showsSessions, let session = session(at: point) {
            rangeSelection?.select(TimelineRange.covering(session.startMs, session.endMs))
            return
        }
        scrubCaptureKind = trackLayout.preferredCaptureKind(at: point)
        scrubDisplayKey = displayKey(at: point)
        scrubTimeMs = nil
        scrub(toX: point.x)
    }

    func scrub(toX x: CGFloat) {
        let t = timeAt(x: min(max(visibleRect.minX, x), visibleRect.maxX))
        guard t != scrubTimeMs else { return }
        scrubTimeMs = t
        onJump?(t, scrubCaptureKind, scrubDisplayKey)
    }

    /// Returns the display key of the stacked lane under `point` in `All` mode, or nil otherwise.
    func displayKey(at point: NSPoint) -> String? {
        guard let model,
              model.isAllDisplaysMode,
              model.displayLanes.count > 1,
              let screenRect = trackLayout.screenRect,
              screenRect.insetBy(dx: 0, dy: -4).contains(point),
              let laneIdx = TimelineDisplayLanePlanner.laneIndex(at: point.y,
                                                                 in: screenRect,
                                                                 laneCount: model.displayLanes.count) else {
            return nil
        }
        return model.displayLanes[laneIdx].display.key
    }

    /// Selects the session's first snapshot and zooms so the session fills most of the viewport.
    func fit(_ session: ActivitySession) {
        guard let model, let clip = enclosingScrollView?.contentView else { return }
        let targetWidth = clip.bounds.width * 0.8
        let msPerPoint = TimelineZoomFit.msPerPoint(timesAsc: layout.times(from: session.startMs, through: session.endMs),
                                                    targetWidth: targetWidth,
                                                    isCompressed: layout.isCompressed,
                                                    compressedGapWidth: TimelineAxisLayout.compressedGapWidth,
                                                    range: TimelineModel.minMsPerPoint...TimelineModel.maxMsPerPoint)
        let leadingX = max(0, (clip.bounds.width - targetWidth) / 2)
        onJump?(session.startMs, .screen, nil)
        if abs(msPerPoint - model.msPerPoint) > 0.5 {
            zoomAnchor = (session.startMs, leadingX)
            model.msPerPoint = msPerPoint
        } else if let scroll = enclosingScrollView {
            let targetX = max(0, min(bounds.width - clip.bounds.width, timelineX(for: session.startMs) - leadingX))
            clip.scroll(to: NSPoint(x: targetX, y: 0))
            scroll.reflectScrolledClipView(clip)
        }
    }

    func timeAt(x: CGFloat) -> Int64 {
        layout.time(atX: x)
    }

    func nearestMetaIndex(to timeMs: Int64, preferredCaptureKind: CaptureKind?) -> Int? {
        guard let model else { return nil }
        return model.indexNearest(to: timeMs,
                                  preferredCaptureKind: preferredCaptureKind,
                                  visibleCaptureKinds: visibleCaptureKinds)
    }

    func cancelTimelineHoverPreview() {
        dismissHoverPopover()
    }
}
