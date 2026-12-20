import AppKit

/// Back-to-back audio captures from one source, drawn as a single stretch.
struct TimelineAudioSpan {
    let sourceKind: AudioSourceKind?
    let startMs: Int64
    var endMs: Int64
    var items: [SnapshotMeta]
}

/// Draws the timeline's audio row.
@MainActor
enum TimelineAudioLaneRenderer {
    /// Captures of one source that follow each other within this gap are one span.
    static let allowedGapMs: Int64 = 1_500

    /// `metas` must be ascending by start time.
    static func mergeSpans(from metas: [SnapshotMeta], endMs: (SnapshotMeta) -> Int64) -> [TimelineAudioSpan] {
        var spans: [TimelineAudioSpan] = []

        for meta in metas {
            let end = endMs(meta)
            if var last = spans.last,
               last.sourceKind == meta.audioSourceKind,
               meta.startedAtMs <= last.endMs + allowedGapMs {
                last.items.append(meta)
                last.endMs = max(last.endMs, end)
                spans[spans.count - 1] = last
            } else {
                spans.append(TimelineAudioSpan(sourceKind: meta.audioSourceKind,
                                               startMs: meta.startedAtMs,
                                               endMs: end,
                                               items: [meta]))
            }
        }

        return spans
    }

    /// `onWaveformLoaded` runs on the main queue when a waveform that was missing arrives.
    static func draw(spans: [TimelineAudioSpan],
                     in rect: NSRect,
                     x: (Int64) -> CGFloat,
                     endMs: (SnapshotMeta) -> Int64,
                     needsToDraw: (NSRect) -> Bool,
                     onWaveformLoaded: @escaping @MainActor () -> Void) {
        guard !spans.isEmpty else { return }

        let laneRect = rect.insetBy(dx: 0, dy: -1)
        NSColor.separatorColor.withAlphaComponent(0.08).setFill()
        NSBezierPath(roundedRect: laneRect, xRadius: laneRect.height / 2, yRadius: laneRect.height / 2).fill()

        for span in spans {
            let spanRect = NSRect(x: x(span.startMs),
                                  y: rect.minY,
                                  width: max(2, x(span.endMs) - x(span.startMs)),
                                  height: rect.height)
            guard needsToDraw(spanRect) else { continue }
            drawAudioWaveformPlaceholder(in: spanRect.insetBy(dx: 1, dy: 1),
                                         color: audioBaseColor(for: span.sourceKind))

            for meta in span.items {
                let x0 = x(meta.startedAtMs)
                let x1 = x(endMs(meta))
                let width = max(2, x1 - x0)
                let segmentRect = NSRect(x: x0, y: rect.minY, width: width, height: rect.height)
                guard needsToDraw(segmentRect) else { continue }

                if let overview = AudioWaveformOverviewCache.shared.cachedOverview(for: meta.path) {
                    drawAudioWaveform(overview,
                                      in: segmentRect.insetBy(dx: 1, dy: 1),
                                      color: audioBaseColor(for: meta))
                } else if AudioWaveformOverviewCache.shared.needsLoad(for: meta.path) {
                    AudioWaveformOverviewCache.shared.loadOverviewAsync(for: meta.path) { overview in
                        guard overview != nil else { return }
                        DispatchQueue.main.async {
                            onWaveformLoaded()
                        }
                    }
                }
            }
        }
    }

    private static func drawAudioWaveform(_ overview: AudioWaveformOverview,
                                   in rect: NSRect,
                                   color: NSColor) {
        guard rect.width >= 3, rect.height >= 4, !overview.bins.isEmpty else { return }

        let midY = rect.midY
        let step = rect.width / CGFloat(max(overview.bins.count, 1))
        let barWidth = max(1, min(2, step - 1))
        color.withAlphaComponent(0.82).setFill()

        for (index, amplitude) in overview.bins.enumerated() {
            let x = rect.minX + CGFloat(index) * step
            let height = max(2, CGFloat(amplitude) * rect.height)
            let barRect = NSRect(x: x,
                                 y: midY - height / 2,
                                 width: barWidth,
                                 height: height)
            NSBezierPath(roundedRect: barRect, xRadius: 1, yRadius: 1).fill()
        }
    }

    private static func drawAudioWaveformPlaceholder(in rect: NSRect, color: NSColor) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: rect.minX, y: rect.midY))
        path.line(to: NSPoint(x: rect.maxX, y: rect.midY))
        color.withAlphaComponent(0.30).setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    private static func audioBaseColor(for meta: SnapshotMeta) -> NSColor {
        audioBaseColor(for: meta.audioSourceKind)
    }

    private static func audioBaseColor(for sourceKind: AudioSourceKind?) -> NSColor {
        switch sourceKind {
        case .microphone:
            return NSColor.secondaryLabelColor
        case .system:
            return NSColor.tertiaryLabelColor
        case nil:
            return NSColor.secondaryLabelColor
        }
    }
}
