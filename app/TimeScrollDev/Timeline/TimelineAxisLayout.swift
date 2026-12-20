import AppKit

/// Where each capture time sits on the timeline's x axis, and back.
@MainActor
struct TimelineAxisLayout {
    static let trailingPadding: CGFloat = 200
    static let compressedGapWidth: CGFloat = 18
    static let empty = TimelineAxisLayout(timesAsc: [], positionsAsc: [], contentWidth: trailingPadding, isCompressed: true, msPerPoint: 1)

    let timesAsc: [Int64]
    let positionsAsc: [CGFloat]
    let contentWidth: CGFloat
    let isCompressed: Bool
    let msPerPoint: Double

    init(model: TimelineModel?, isCompressed: Bool) {
        guard let model else {
            self = .empty
            return
        }

        self.init(timesAsc: model.metas.map(\.startedAtMs).sorted(), isCompressed: isCompressed, msPerPoint: model.msPerPoint)
    }

    /// `timesAsc` must be ascending.
    init(timesAsc: [Int64], isCompressed: Bool, msPerPoint: Double) {
        let msPerPoint = max(1.0, msPerPoint)
        let positions = Self.makePositions(timesAsc: timesAsc, isCompressed: isCompressed, msPerPoint: msPerPoint)
        self.init(timesAsc: timesAsc,
                  positionsAsc: positions,
                  contentWidth: (positions.last ?? 0) + Self.trailingPadding,
                  isCompressed: isCompressed,
                  msPerPoint: msPerPoint)
    }

    private init(timesAsc: [Int64], positionsAsc: [CGFloat], contentWidth: CGFloat, isCompressed: Bool, msPerPoint: Double) {
        self.timesAsc = timesAsc
        self.positionsAsc = positionsAsc
        self.contentWidth = contentWidth
        self.isCompressed = isCompressed
        self.msPerPoint = msPerPoint
    }

    func x(for timeMs: Int64) -> CGFloat {
        guard !timesAsc.isEmpty else { return 0 }
        guard timesAsc.count > 1 else { return 0 }
        guard isCompressed else {
            return CGFloat(Double(max(0, timeMs - timesAsc[0])) / msPerPoint)
        }

        if timeMs <= timesAsc[0] { return positionsAsc[0] }
        if let lastTime = timesAsc.last, timeMs >= lastTime {
            return positionsAsc.last ?? 0
        }

        let upperIndex = Self.firstIndex(in: timesAsc, atOrAfter: timeMs)
        if timesAsc[upperIndex] == timeMs { return positionsAsc[upperIndex] }
        let lowerIndex = max(0, upperIndex - 1)
        let startTime = timesAsc[lowerIndex]
        let endTime = timesAsc[upperIndex]
        let timeSpan = max(1, endTime - startTime)
        let fraction = CGFloat(Double(timeMs - startTime) / Double(timeSpan))
        return positionsAsc[lowerIndex] + (positionsAsc[upperIndex] - positionsAsc[lowerIndex]) * fraction
    }

    /// Capture times in `[fromMs, throughMs]`, ascending.
    func times(from fromMs: Int64, through throughMs: Int64) -> [Int64] {
        func firstIndex(where isPast: (Int64) -> Bool) -> Int {
            var low = 0
            var high = timesAsc.count
            while low < high {
                let mid = (low + high) / 2
                if isPast(timesAsc[mid]) { high = mid } else { low = mid + 1 }
            }
            return low
        }
        let lower = firstIndex { $0 >= fromMs }
        let upper = firstIndex { $0 > throughMs }
        return lower < upper ? Array(timesAsc[lower..<upper]) : []
    }

    func time(atX x: CGFloat) -> Int64 {
        guard !timesAsc.isEmpty else { return 0 }
        guard positionsAsc.count > 1 else { return timesAsc[0] }
        let maxX = positionsAsc.last ?? 0
        let clampedX = min(max(0, x), maxX)

        guard isCompressed else {
            return timesAsc[0] + Int64((Double(clampedX) * msPerPoint).rounded())
        }

        if clampedX <= positionsAsc[0] { return timesAsc[0] }
        if clampedX >= maxX { return timesAsc.last ?? timesAsc[0] }

        let upperIndex = Self.firstIndex(in: positionsAsc, atOrAfter: clampedX)
        if positionsAsc[upperIndex] == clampedX { return timesAsc[upperIndex] }
        let lowerIndex = max(0, upperIndex - 1)
        let startX = positionsAsc[lowerIndex]
        let endX = positionsAsc[upperIndex]
        let spanX = max(1, endX - startX)
        let fraction = Double((clampedX - startX) / spanX)
        let deltaTime = Double(timesAsc[upperIndex] - timesAsc[lowerIndex]) * fraction
        return timesAsc[lowerIndex] + Int64(deltaTime.rounded())
    }

    private static func makePositions(timesAsc: [Int64], isCompressed: Bool, msPerPoint: Double) -> [CGFloat] {
        guard !timesAsc.isEmpty else { return [] }
        guard isCompressed else {
            let origin = timesAsc[0]
            return timesAsc.map { CGFloat(Double(max(0, $0 - origin)) / msPerPoint) }
        }

        var positions: [CGFloat] = [0]
        guard timesAsc.count > 1 else { return positions }

        for i in 1..<timesAsc.count {
            let gapMs = max(0, timesAsc[i] - timesAsc[i - 1])
            let linearWidth = CGFloat(Double(gapMs) / msPerPoint)
            positions.append((positions.last ?? 0) + min(linearWidth, compressedGapWidth))
        }
        return positions
    }

    private static func firstIndex(in values: [Int64], atOrAfter target: Int64) -> Int {
        var low = 0
        var high = values.count - 1
        while low < high {
            let mid = (low + high) / 2
            if values[mid] < target {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    private static func firstIndex(in values: [CGFloat], atOrAfter target: CGFloat) -> Int {
        var low = 0
        var high = values.count - 1
        while low < high {
            let mid = (low + high) / 2
            if values[mid] < target {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }
}
