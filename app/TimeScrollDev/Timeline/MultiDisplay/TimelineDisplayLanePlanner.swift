import CoreGraphics
import Foundation

/// One display's chronological screen segments for the stacked multi-display timeline bar.
struct TimelineDisplayLane: Equatable {
  let display: DisplayInfo
  let label: String
  let segments: [TimelineSegment]
}

/// Builds chronological segments for a single stream or per-display stacked lanes and computes
/// vertical lane geometry for `TimelineBarNSView`. Pure logic so it can be unit-tested.
enum TimelineDisplayLanePlanner {
  static let inactivityBreakMs: Int64 = 60_000
  static let laneSpacing: CGFloat = 2

  private struct SegmentKey: Hashable {
    let appBundleId: String?
    let appName: String?
    let captureKind: CaptureKind
    let audioSourceKind: AudioSourceKind?

    init(meta: SnapshotMeta) {
      appBundleId = meta.appBundleId
      appName = meta.appName
      captureKind = meta.captureKind
      audioSourceKind = meta.audioSourceKind
    }
  }

  /// Groups ascending-time snapshots into smoothed app-color segments.
  static func buildSegments(from asc: [SnapshotMeta],
                            resolvedEndMs: (SnapshotMeta) -> Int64) -> [TimelineSegment] {
    guard !asc.isEmpty else { return [] }
    var segments: [TimelineSegment] = []

    var current = asc[0]
    var segmentKey = SegmentKey(meta: current)
    var segStart = current.startedAtMs
    var lastEnd = resolvedEndMs(current)
    var nonAppAccum: Int64 = 0

    func appendCurrentSegment() {
      segments.append(
        TimelineSegment(
          appBundleId: current.appBundleId,
          appName: current.appName,
          captureKind: current.captureKind,
          audioSourceKind: current.audioSourceKind,
          startMs: segStart,
          endMs: max(lastEnd, segStart),
          toleratedNonAppMs: Int64((0.10 * Double(max(0, lastEnd - segStart))).rounded(.up)),
          actualNonAppMs: nonAppAccum
        )
      )
    }

    guard asc.count > 1 else {
      appendCurrentSegment()
      return segments
    }

    for index in 1..<asc.count {
      let item = asc[index]
      let itemKey = SegmentKey(meta: item)
      let previous = asc[index - 1]
      let dt = max(0, item.startedAtMs - previous.startedAtMs)

      if dt > inactivityBreakMs {
        appendCurrentSegment()
        current = item
        segmentKey = itemKey
        segStart = item.startedAtMs
        lastEnd = resolvedEndMs(item)
        nonAppAccum = 0
        continue
      }

      if itemKey == segmentKey {
        current = item
        lastEnd = max(lastEnd, resolvedEndMs(item))
        continue
      }

      let provisional = max(1, item.startedAtMs - segStart)
      let allowed = Int64((0.10 * Double(provisional)).rounded(.up))
      if nonAppAccum + dt <= allowed {
        nonAppAccum += dt
        lastEnd = max(lastEnd, resolvedEndMs(item))
      } else {
        appendCurrentSegment()
        current = item
        segmentKey = itemKey
        segStart = item.startedAtMs
        lastEnd = resolvedEndMs(item)
        nonAppAccum = 0
      }
    }

    appendCurrentSegment()
    return segments
  }

  /// Builds one chronological lane per display present in `displayIndex` (in physical desk order).
  static func buildLanes(metas: [SnapshotMeta],
                         displayIndex: DisplayTimelineIndex,
                         resolvedEndMs: (SnapshotMeta) -> Int64) -> [TimelineDisplayLane] {
    let displays = displayIndex.presentDisplays
    guard displays.count > 1 else { return [] }

    let minScreenMs = displayIndex.captureRuns.first?.lowerBound
    let maxScreenMs = displayIndex.captureRuns.last?.upperBound

    var lanes: [TimelineDisplayLane] = []
    lanes.reserveCapacity(displays.count)

    for display in displays {
      let label = displayIndex.labelsByKey[display.key] ?? display.name
      if let indicesDesc = displayIndex.indicesByDisplayKey[display.key], !indicesDesc.isEmpty {
        var asc: [SnapshotMeta] = []
        asc.reserveCapacity(indicesDesc.count)
        for idx in indicesDesc.reversed() {
          asc.append(metas[idx])
        }
        let segments = buildSegments(from: asc, resolvedEndMs: resolvedEndMs)
        lanes.append(TimelineDisplayLane(display: display, label: label, segments: segments))
      } else if let carry = displayIndex.carryInFramesByDisplayKey[display.key],
                let startMs = minScreenMs,
                let endMs = maxScreenMs {
        let clampedEnd: Int64 = {
          if let topology = displayIndex.topologyInterval(containing: startMs),
             topology.displayKeys.contains(display.key),
             let topoEnd = topology.endedAtMs {
            return min(endMs, max(startMs, topoEnd))
          }
          return endMs
        }()
        let seg = TimelineSegment(appBundleId: carry.appBundleId,
                                  appName: carry.appName,
                                  captureKind: .screen,
                                  audioSourceKind: nil,
                                  startMs: startMs,
                                  endMs: clampedEnd,
                                  toleratedNonAppMs: 0,
                                  actualNonAppMs: 0)
        lanes.append(TimelineDisplayLane(display: display, label: label, segments: [seg]))
      }
    }
    return lanes
  }

  /// Splits `screenRect` vertically into `laneCount` equal strips separated by `spacing`.
  static func laneRects(in screenRect: CGRect,
                        laneCount: Int,
                        spacing: CGFloat = laneSpacing) -> [CGRect] {
    guard laneCount > 0 else { return [] }
    if laneCount == 1 { return [screenRect] }
    let totalGap = spacing * CGFloat(laneCount - 1)
    let height = max(2, (screenRect.height - totalGap) / CGFloat(laneCount))
    return (0..<laneCount).map { index in
      let y = screenRect.minY + CGFloat(index) * (height + spacing)
      return CGRect(x: screenRect.minX, y: y, width: screenRect.width, height: height)
    }
  }

  /// Maps a point's Y coordinate inside `screenRect` to its lane index (`0..<laneCount`).
  static func laneIndex(at y: CGFloat,
                        in screenRect: CGRect,
                        laneCount: Int,
                        spacing: CGFloat = laneSpacing) -> Int? {
    guard laneCount > 1, screenRect.height > 0 else { return nil }
    let rects = laneRects(in: screenRect, laneCount: laneCount, spacing: spacing)
    if let direct = rects.firstIndex(where: { y >= $0.minY - spacing / 2 && y <= $0.maxY + spacing / 2 }) {
      return direct
    }
    if y < screenRect.minY { return 0 }
    if y > screenRect.maxY { return laneCount - 1 }
    return rects.enumerated().min(by: { abs($0.element.midY - y) < abs($1.element.midY - y) })?.offset
  }
}
