import AppKit

@MainActor
extension TimelineBarNSView {
    func drawTicks(model m: TimelineModel, in rect: NSRect) {
        if isCompressed {
            drawCompressedTicks(in: rect)
            return
        }

        let majorStep = pickMajorTickStep(msPerPoint: m.msPerPoint)
        let minorStep = majorStep / 5
        // Include the preceding major tick and label overhang at the viewport edges.
        let start = max(m.minTimeMs, layout.time(atX: visibleRect.minX - 100) - majorStep)
        let end = min(m.maxTimeMs, layout.time(atX: visibleRect.maxX + 100) + majorStep)
        let yTop = rect.minY + 8
        let tickHeightMajor: CGFloat = 8
        let tickHeightMinor: CGFloat = 4
        if end <= start { return }
        // Align majors to local wall-clock steps so midnight is always a major tick.
        let tzOffsetMs = Int64(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(start) / 1000))) * 1000
        let firstMajor = (((start + tzOffsetMs) / majorStep) + 1) * majorStep - tzOffsetMs
        var t = firstMajor
        while t < end {
            let xPos = timelineX(for: t)
            // Major tick
            NSColor.separatorColor.setStroke()
            let p = NSBezierPath()
            p.move(to: NSPoint(x: xPos, y: yTop))
            p.line(to: NSPoint(x: xPos, y: yTop + tickHeightMajor))
            p.lineWidth = 1
            p.stroke()
            // Label: date at midnight, time otherwise
            let date = Date(timeIntervalSince1970: TimeInterval(t)/1000)
            let isMidnight = Calendar.current.startOfDay(for: date) == date
            drawTickLabel(isMidnight ? Self.dayFormatter.string(from: date) : Self.timeFormatter.string(from: date),
                          emphasized: isMidnight, centeredAt: xPos, y: yTop + tickHeightMajor + 2)
            // Minor ticks between this and next major
            var mt = t + minorStep
            let nextMajor = t + majorStep
            while mt < min(nextMajor, end) {
                let mx = timelineX(for: mt)
                NSColor.separatorColor.withAlphaComponent(0.5).setStroke()
                let mp = NSBezierPath()
                mp.move(to: NSPoint(x: mx, y: yTop))
                mp.line(to: NSPoint(x: mx, y: yTop + tickHeightMinor))
                mp.lineWidth = 1
                mp.stroke()
                mt += minorStep
            }
            t += majorStep
        }
    }

    func drawCompressedTicks(in rect: NSRect) {
        guard !layout.timesAsc.isEmpty else { return }
        let ticks = compressedTicks()
        let yTop = rect.minY + 8
        let majorTickHeight: CGFloat = 8
        let minorTickHeight: CGFloat = 4
        let visibleMaxX = visibleRect.maxX + 100

        var index = TimelineTickPlanner.firstIndex(atOrAfter: visibleRect.minX - 100, in: ticks)
        while index < ticks.count, ticks[index].x <= visibleMaxX {
            let tick = ticks[index]
            index += 1
            let color = tick.isMajor ? NSColor.separatorColor : NSColor.separatorColor.withAlphaComponent(0.5)
            color.setStroke()
            let path = NSBezierPath()
            path.move(to: NSPoint(x: tick.x, y: yTop))
            path.line(to: NSPoint(x: tick.x, y: yTop + (tick.isMajor ? majorTickHeight : minorTickHeight)))
            path.lineWidth = 1
            path.stroke()

            if let label = tick.label {
                drawTickLabel(label, emphasized: tick.emphasized, centeredAt: tick.x, y: yTop + majorTickHeight + 2)
            }
        }
    }

    /// Planning walks every snapshot, so it is cached until the layout or the view width changes.
    func compressedTicks() -> [TimelineTick] {
        let key = TickCacheKey(revision: layoutRevision, msPerPoint: layout.msPerPoint, width: bounds.width)
        if let cached = tickCache, cached.key == key { return cached.ticks }
        let ticks = TimelineTickPlanner.plan(
            timesAsc: layout.timesAsc,
            positionsAsc: layout.positionsAsc,
            viewWidth: bounds.width,
            labelText: { timeMs, includesDay in
                let date = Date(timeIntervalSince1970: TimeInterval(timeMs) / 1000)
                return (includesDay ? Self.dayTimeFormatter : Self.timeFormatter).string(from: date)
            },
            labelWidth: { [self] text, emphasized in tickLabelSize(text, emphasized: emphasized).width }
        )
        tickCache = (key, ticks)
        return ticks
    }

    static func labelAttributes(emphasized: Bool) -> [NSAttributedString.Key: Any] {
        [
            .font: NSFont.systemFont(ofSize: 10, weight: emphasized ? .semibold : .regular),
            .foregroundColor: emphasized ? NSColor.labelColor : NSColor.secondaryLabelColor
        ]
    }

    func tickLabelSize(_ text: String, emphasized: Bool) -> NSSize {
        (text as NSString).size(withAttributes: Self.labelAttributes(emphasized: emphasized))
    }

    func drawTickLabel(_ text: String, emphasized: Bool, centeredAt x: CGFloat, y: CGFloat) {
        let width = tickLabelSize(text, emphasized: emphasized).width
        let originX = TimelineTickPlanner.labelOriginX(centeredAt: x, width: width, viewWidth: bounds.width)
        (text as NSString).draw(at: NSPoint(x: originX, y: y), withAttributes: Self.labelAttributes(emphasized: emphasized))
    }

    static func formatter(template: String) -> DateFormatter {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate(template)
        return f
    }

    static let timeFormatter = formatter(template: "jmm")
    static let dayFormatter = formatter(template: "EEEdMMM")
    static let dayTimeFormatter = formatter(template: "EEEdMMMjmm")

    func pickMajorTickStep(msPerPoint: Double) -> Int64 {
        // Ensure ~>=80 px between major ticks
        let pxTarget: Double = 80
        let targetMs = max(1, msPerPoint * pxTarget)
        let candidates: [Int64] = [60_000, 5*60_000, 10*60_000, 30*60_000, 3_600_000, 2*3_600_000, 6*3_600_000, 12*3_600_000, 86_400_000]
        for c in candidates {
            if Double(c) >= targetMs { return c }
        }
        return candidates.last ?? 3_600_000
    }
}
