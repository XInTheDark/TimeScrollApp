import CoreGraphics
import Foundation

/// Precomputed per-display index over a `TimelineModel`'s loaded snapshots (`metas`, newest first).
/// Built once per data/display refresh so scrubbing, hover previews, arrow-key stepping, and
/// synchronised moment resolution stay O(log N) on the hot path.
struct DisplayTimelineIndex: Equatable, Sendable {
  /// Global gap across all displays that separates independent recording runs (15 minutes).
  static let captureBreakMs: Int64 = 15 * 60 * 1_000
  /// Small grace window so simultaneous captures that start a few seconds apart still pair at run start.
  static let startupJitterMs: Int64 = 10_000
  /// Cross-display frames within this window are treated as one moment when stepping in `All` mode.
  static let momentMergeMs: Int64 = 450

  static let empty = DisplayTimelineIndex(metas: [], knownDisplays: [])

  let orderedDisplays: [DisplayInfo]
  let labelsByKey: [String: String]
  /// Snapshot indices into `metas` (sorted ascending by index = descending by `startedAtMs`).
  let indicesByDisplayKey: [String: [Int]]
  /// Contiguous screen-capture runs in ascending time order.
  let captureRuns: [ClosedRange<Int64>]
  /// Recorded connected-display topology spans in ascending `startedAtMs` order.
  let topologyIntervals: [DisplayTopologyInterval]
  /// Latest screen snapshot strictly older than the loaded page for displays that stayed static
  /// across the page boundary.
  let carryInFramesByDisplayKey: [String: SnapshotMeta]

  var hasMultipleDisplays: Bool {
    Set(indicesByDisplayKey.keys).union(carryInFramesByDisplayKey.keys).count > 1
  }

  /// Displays that actually have at least one loaded or carry-in frame, in physical order.
  var presentDisplays: [DisplayInfo] {
    let keys = Set(indicesByDisplayKey.keys).union(carryInFramesByDisplayKey.keys)
    return orderedDisplays.filter { keys.contains($0.key) }
  }

  init(metas: [SnapshotMeta],
       knownDisplays: [DisplayInfo],
       topologyIntervals: [DisplayTopologyInterval] = [],
       carryInFramesByDisplayKey: [String: SnapshotMeta] = [:]) {
    var byKey: [String: [Int]] = [:]
    var screenTimesAsc: [Int64] = []
    screenTimesAsc.reserveCapacity(metas.count)

    for index in metas.indices {
      let meta = metas[index]
      guard meta.captureKind == .screen else { continue }
      if let key = meta.displayKey, !key.isEmpty {
        byKey[key, default: []].append(index)
      }
      screenTimesAsc.append(meta.startedAtMs)
    }
    screenTimesAsc.reverse()

    var runs: [ClosedRange<Int64>] = []
    if let first = screenTimesAsc.first {
      var runStart = first
      var runEnd = first
      for t in screenTimesAsc.dropFirst() {
        if t - runEnd > Self.captureBreakMs {
          runs.append(runStart...runEnd)
          runStart = t
          runEnd = t
        } else if t > runEnd {
          runEnd = t
        }
      }
      runs.append(runStart...runEnd)
    }

    var displayMap: [String: DisplayInfo] = [:]
    for info in knownDisplays {
      displayMap[info.key] = info
    }
    let allDiscoveredKeys = Set(byKey.keys).union(carryInFramesByDisplayKey.keys)
    let unknownKeys = allDiscoveredKeys.filter { displayMap[$0] == nil }.sorted()
    for (offset, key) in unknownKeys.enumerated() {
      displayMap[key] = DisplayInfo(key: key,
                                    displayID: nil,
                                    name: "Display \(displayMap.count + offset + 1)",
                                    bounds: .zero,
                                    isMain: false,
                                    updatedAtMs: 0)
    }

    let ordered = DisplayInfo.orderedPhysically(Array(displayMap.values))
    orderedDisplays = ordered
    labelsByKey = DisplayInfo.labels(for: ordered)
    indicesByDisplayKey = byKey
    captureRuns = runs
    self.topologyIntervals = topologyIntervals.sorted {
      $0.startedAtMs != $1.startedAtMs ? $0.startedAtMs < $1.startedAtMs : $0.id < $1.id
    }
    self.carryInFramesByDisplayKey = carryInFramesByDisplayKey
  }

  func displayLabel(for key: String?) -> String? {
    guard let key else { return nil }
    return labelsByKey[key]
  }

  /// Resolves every display that was active at `timeMs`.
  /// When a topology interval covers `timeMs`, only displays connected in that interval are shown
  /// so unplugged monitors disappear immediately at disconnect time. Displays whose latest frame
  /// fell before the loaded page boundary are recovered via `carryInFramesByDisplayKey`.
  func activeFrames(at timeMs: Int64, selectedIndex: Int, metas: [SnapshotMeta]) -> [ResolvedDisplayFrame] {
    guard let run = captureRun(containing: timeMs) else { return [] }
    let topology = topologyInterval(containing: timeMs)
    let selectedKey = metas.indices.contains(selectedIndex) ? metas[selectedIndex].displayKey : nil
    let lowerBound = topology.map { min(run.upperBound, max(run.lowerBound, $0.startedAtMs - Self.startupJitterMs)) } ?? run.lowerBound
    let effectiveWindow = lowerBound...run.upperBound

    var resolved: [(display: DisplayInfo, label: String, meta: SnapshotMeta, metaIndex: Int?)] = []
    resolved.reserveCapacity(orderedDisplays.count)

    for display in orderedDisplays {
      if let topology, !topology.displayKeys.contains(display.key), display.key != selectedKey {
        continue
      }
      if let indices = indicesByDisplayKey[display.key], !indices.isEmpty,
         let idx = latestIndex(in: indices,
                               atOrBefore: timeMs,
                               within: effectiveWindow,
                               metas: metas) {
        resolved.append((display, labelsByKey[display.key] ?? display.name, metas[idx], idx))
      } else if let carry = carryInFrame(for: display.key, at: timeMs, run: run, topology: topology) {
        resolved.append((display, labelsByKey[display.key] ?? display.name, carry, nil))
      }
    }

    return resolved.enumerated().map { offset, item in
      ResolvedDisplayFrame(display: item.display,
                           label: item.label,
                           shortcutNumber: offset + 1,
                           meta: item.meta,
                           metaIndex: item.metaIndex,
                           isSelected: item.metaIndex != nil && item.metaIndex == selectedIndex)
    }
  }

  func carryInFrame(for displayKey: String, at timeMs: Int64) -> SnapshotMeta? {
    guard let run = captureRun(containing: timeMs) else { return carryInFramesByDisplayKey[displayKey] }
    let topology = topologyInterval(containing: timeMs)
    return carryInFrame(for: displayKey, at: timeMs, run: run, topology: topology)
  }

  private func carryInFrame(for displayKey: String,
                            at timeMs: Int64,
                            run: ClosedRange<Int64>,
                            topology: DisplayTopologyInterval?) -> SnapshotMeta? {
    guard let carry = carryInFramesByDisplayKey[displayKey],
          carry.startedAtMs <= timeMs else {
      return nil
    }
    if let topology {
      guard topology.displayKeys.contains(displayKey),
            carry.startedAtMs >= topology.startedAtMs - Self.startupJitterMs else {
        return nil
      }
      return carry
    }
    guard run.lowerBound - carry.startedAtMs <= Self.captureBreakMs else { return nil }
    return carry
  }

  /// Returns the topology interval covering `timeMs`, preferring strict containment and falling
  /// back to a small boundary tolerance for frames captured right at start/stop.
  func topologyInterval(containing timeMs: Int64) -> DisplayTopologyInterval? {
    guard !topologyIntervals.isEmpty else { return nil }
    // Upper bound for `startedAtMs <= timeMs + startupJitterMs`.
    let limit = timeMs + Self.startupJitterMs
    var low = 0
    var high = topologyIntervals.count
    while low < high {
      let mid = (low + high) / 2
      if topologyIntervals[mid].startedAtMs <= limit { low = mid + 1 } else { high = mid }
    }
    var strictMatch: DisplayTopologyInterval?
    var boundaryMatch: (interval: DisplayTopologyInterval, distance: Int64)?
    var cursor = low - 1
    while cursor >= 0 {
      let interval = topologyIntervals[cursor]
      if interval.contains(timeMs, toleranceMs: 0) {
        strictMatch = interval
        break
      }
      if interval.contains(timeMs, toleranceMs: Self.startupJitterMs) {
        let dist: Int64
        if timeMs < interval.startedAtMs {
          dist = interval.startedAtMs - timeMs
        } else if let end = interval.endedAtMs, timeMs > end {
          dist = timeMs - end
        } else {
          dist = 0
        }
        if boundaryMatch == nil || dist < boundaryMatch!.distance {
          boundaryMatch = (interval, dist)
        }
      } else if let end = interval.endedAtMs, end < timeMs - Self.startupJitterMs {
        // Earlier intervals ended well before `timeMs` (and non-overlapping intervals precede this).
        break
      }
      cursor -= 1
    }
    return strictMatch ?? boundaryMatch?.interval
  }

  /// Finds the best snapshot index for `displayKey` when flipping monitors at timestamp `timeMs`.
  func indexForDisplay(_ displayKey: String, at timeMs: Int64, metas: [SnapshotMeta]) -> Int? {
    guard let indices = indicesByDisplayKey[displayKey], !indices.isEmpty else { return nil }
    if let run = captureRun(containing: timeMs) {
      let topology = topologyInterval(containing: timeMs)
      let lowerBound = topology.map { min(run.upperBound, max(run.lowerBound, $0.startedAtMs - Self.startupJitterMs)) } ?? run.lowerBound
      if let inRun = latestIndex(in: indices, atOrBefore: timeMs, within: lowerBound...run.upperBound, metas: metas) {
        return inRun
      }
    }
    return nearestIndex(in: indices, to: timeMs, metas: metas)
  }

  /// Finds the nearest snapshot index to `timeMs` for `preferredDisplayKey` if that display is active
  /// in the capture run near `timeMs`. Returns nil when the caller should fall back to unfiltered lookup.
  func nearestIndexForDisplay(_ displayKey: String,
                              to timeMs: Int64,
                              startedAtRange: ClosedRange<Int64>? = nil,
                              metas: [SnapshotMeta]) -> Int? {
    if let topology = topologyInterval(containing: timeMs),
       !topology.displayKeys.contains(displayKey) {
      return nil
    }
    guard let indices = indicesByDisplayKey[displayKey], !indices.isEmpty else { return nil }
    if let run = captureRun(nearestTo: timeMs),
       let idx = nearestIndex(in: indices, to: timeMs, within: run, startedAtRange: startedAtRange, metas: metas) {
      return idx
    }
    return nil
  }

  /// Steps one frame older (`older == true`) or newer (`older == false`) according to `mode`.
  /// - In `.single(key)`, stays locked to `key` whenever `key` has frames in the current run,
  ///   crossing gracefully into another run only if `key` has no frames there.
  /// - In `.all`, skips simultaneous cross-display captures within `momentMergeMs` so each press
  ///   moves one distinct moment forward or backward.
  func stepIndex(from currentIndex: Int,
                 older: Bool,
                 mode: DisplayViewMode,
                 metas: [SnapshotMeta]) -> Int? {
    guard metas.indices.contains(currentIndex) else { return nil }
    let current = metas[currentIndex]

    if current.captureKind != .screen {
      let candidate = older ? currentIndex + 1 : currentIndex - 1
      return metas.indices.contains(candidate) ? candidate : nil
    }

    switch mode {
    case .single(let key):
      guard hasMultipleDisplays, !key.isEmpty, let indices = indicesByDisplayKey[key], !indices.isEmpty else {
        let candidate = older ? currentIndex + 1 : currentIndex - 1
        return metas.indices.contains(candidate) ? candidate : nil
      }
      return stepSingleDisplay(from: currentIndex,
                               currentTimeMs: current.startedAtMs,
                               displayKey: key,
                               displayIndices: indices,
                               older: older,
                               metas: metas)

    case .all:
      return stepAllDisplays(from: currentIndex, older: older, metas: metas)
    }
  }

  private func stepSingleDisplay(from currentIndex: Int,
                                 currentTimeMs: Int64,
                                 displayKey: String,
                                 displayIndices: [Int],
                                 older: Bool,
                                 metas: [SnapshotMeta]) -> Int? {
    let pos = lowerBound(in: displayIndices, target: currentIndex)
    let targetSameDisplay: Int?
    if pos < displayIndices.count, displayIndices[pos] == currentIndex {
      let nextPos = older ? pos + 1 : pos - 1
      targetSameDisplay = displayIndices.indices.contains(nextPos) ? displayIndices[nextPos] : nil
    } else {
      let nextPos = older ? pos : pos - 1
      targetSameDisplay = displayIndices.indices.contains(nextPos) ? displayIndices[nextPos] : nil
    }

    // Check if stepping to `targetSameDisplay` stays in the current run or immediately reaches the next run.
    let currentRunIdx = captureRunIndex(containing: currentTimeMs)
    if let target = targetSameDisplay {
      if let currentRunIdx,
         let targetRunIdx = captureRunIndex(containing: metas[target].startedAtMs),
         abs(targetRunIdx - currentRunIdx) <= 1 {
        return target
      }
      // If a single-display run lies between `currentRunIdx` and `target`, enter that intermediate run
      // instead of skipping over an entire stretch of history where this display was unplugged.
      if let currentRunIdx {
        let adjacentRunIdx = older ? currentRunIdx - 1 : currentRunIdx + 1
        if captureRuns.indices.contains(adjacentRunIdx),
           !displayHasFrame(displayIndices, in: captureRuns[adjacentRunIdx], metas: metas),
           let boundary = boundaryScreenIndex(in: captureRuns[adjacentRunIdx], newest: older, metas: metas) {
          return boundary
        }
      }
      return target
    }

    // No further frames for this display at all; allow crossing into an adjacent run where this display was absent.
    if let currentRunIdx {
      let adjacentRunIdx = older ? currentRunIdx - 1 : currentRunIdx + 1
      if captureRuns.indices.contains(adjacentRunIdx),
         !displayHasFrame(displayIndices, in: captureRuns[adjacentRunIdx], metas: metas),
         let boundary = boundaryScreenIndex(in: captureRuns[adjacentRunIdx], newest: older, metas: metas) {
        return boundary
      }
    }
    return nil
  }

  private func stepAllDisplays(from currentIndex: Int, older: Bool, metas: [SnapshotMeta]) -> Int? {
    let originTime = metas[currentIndex].startedAtMs
    let originKey = metas[currentIndex].displayKey
    let delta = older ? 1 : -1
    var cursor = currentIndex + delta
    var fallback: Int? = nil

    while metas.indices.contains(cursor) {
      let candidate = metas[cursor]
      if candidate.captureKind != .screen {
        return cursor
      }
      if fallback == nil { fallback = cursor }
      let dt = abs(candidate.startedAtMs - originTime)
      if dt > Self.momentMergeMs || candidate.displayKey == originKey {
        return cursor
      }
      cursor += delta
    }
    return fallback
  }

  // MARK: - Binary search helpers

  private func captureRunIndex(containing timeMs: Int64) -> Int? {
    guard !captureRuns.isEmpty else { return nil }
    var low = 0
    var high = captureRuns.count
    while low < high {
      let mid = (low + high) / 2
      if captureRuns[mid].upperBound < timeMs {
        low = mid + 1
      } else {
        high = mid
      }
    }
    if low < captureRuns.count, captureRuns[low].contains(timeMs) {
      return low
    }
    return nil
  }

  private func captureRun(containing timeMs: Int64) -> ClosedRange<Int64>? {
    captureRunIndex(containing: timeMs).map { captureRuns[$0] }
  }

  private func captureRun(nearestTo timeMs: Int64) -> ClosedRange<Int64>? {
    guard !captureRuns.isEmpty else { return nil }
    var low = 0
    var high = captureRuns.count
    while low < high {
      let mid = (low + high) / 2
      if captureRuns[mid].upperBound < timeMs {
        low = mid + 1
      } else {
        high = mid
      }
    }
    if low < captureRuns.count, captureRuns[low].contains(timeMs) {
      return captureRuns[low]
    }
    let after = low < captureRuns.count ? captureRuns[low] : nil
    let before = low > 0 ? captureRuns[low - 1] : nil
    switch (before, after) {
    case (nil, nil): return nil
    case (let b?, nil): return b
    case (nil, let a?): return a
    case (let b?, let a?):
      return (timeMs - b.upperBound) <= (a.lowerBound - timeMs) ? b : a
    }
  }

  private func displayHasFrame(_ indices: [Int], in run: ClosedRange<Int64>, metas: [SnapshotMeta]) -> Bool {
    let pos = firstPositionAtOrBefore(timeMs: run.upperBound, in: indices, metas: metas)
    guard pos < indices.count else { return false }
    return metas[indices[pos]].startedAtMs >= run.lowerBound
  }

  private func boundaryScreenIndex(in run: ClosedRange<Int64>, newest: Bool, metas: [SnapshotMeta]) -> Int? {
    // `metas` is DESC by startedAtMs.
    var low = 0
    var high = metas.count
    let targetTime = newest ? run.upperBound : run.lowerBound
    while low < high {
      let mid = (low + high) / 2
      if metas[mid].startedAtMs > targetTime { low = mid + 1 } else { high = mid }
    }
    if newest {
      var cursor = low
      while cursor < metas.count, metas[cursor].startedAtMs >= run.lowerBound {
        if metas[cursor].captureKind == .screen { return cursor }
        cursor += 1
      }
    } else {
      // Find the oldest screen row in `run`.
      var cursor = min(low, metas.count - 1)
      while cursor + 1 < metas.count, metas[cursor + 1].startedAtMs >= run.lowerBound {
        cursor += 1
      }
      while cursor >= 0, metas[cursor].startedAtMs <= run.upperBound {
        if metas[cursor].captureKind == .screen { return cursor }
        cursor -= 1
      }
    }
    return nil
  }

  /// Latest frame of a display at or before `timeMs` inside `run`, allowing a small startup jitter
  /// right at the start of the run.
  private func latestIndex(in indices: [Int],
                           atOrBefore timeMs: Int64,
                           within run: ClosedRange<Int64>,
                           metas: [SnapshotMeta]) -> Int? {
    let pos = firstPositionAtOrBefore(timeMs: timeMs, in: indices, metas: metas)
    if pos < indices.count {
      let idx = indices[pos]
      if metas[idx].startedAtMs >= run.lowerBound {
        return idx
      }
    }
    // Check slightly newer frame at the beginning of a run (startup jitter between streams).
    if pos > 0 {
      let newerIdx = indices[pos - 1]
      let newerTime = metas[newerIdx].startedAtMs
      if newerTime <= run.upperBound && newerTime - timeMs <= Self.startupJitterMs {
        return newerIdx
      }
    }
    return nil
  }

  private func nearestIndex(in indices: [Int],
                            to timeMs: Int64,
                            within run: ClosedRange<Int64>? = nil,
                            startedAtRange: ClosedRange<Int64>? = nil,
                            metas: [SnapshotMeta]) -> Int? {
    func allowed(_ idx: Int) -> Bool {
      let t = metas[idx].startedAtMs
      if let run, !run.contains(t) { return false }
      if let startedAtRange, !startedAtRange.contains(t) { return false }
      return true
    }

    let pos = firstPositionAtOrBefore(timeMs: timeMs, in: indices, metas: metas)
    var olderPos = pos
    while olderPos < indices.count, !allowed(indices[olderPos]) {
      if let run, metas[indices[olderPos]].startedAtMs < run.lowerBound { olderPos = indices.count; break }
      olderPos += 1
    }
    var newerPos = pos - 1
    while newerPos >= 0, !allowed(indices[newerPos]) {
      if let run, metas[indices[newerPos]].startedAtMs > run.upperBound { newerPos = -1; break }
      newerPos -= 1
    }

    let hasNewer = newerPos >= 0
    let hasOlder = olderPos < indices.count
    switch (hasNewer, hasOlder) {
    case (false, false): return nil
    case (true, false): return indices[newerPos]
    case (false, true): return indices[olderPos]
    case (true, true):
      let newerIdx = indices[newerPos]
      let olderIdx = indices[olderPos]
      let newerDelta = metas[newerIdx].startedAtMs - timeMs
      let olderDelta = timeMs - metas[olderIdx].startedAtMs
      return newerDelta <= olderDelta ? newerIdx : olderIdx
    }
  }

  /// First position in `indices` (which are DESC by `startedAtMs`) with `startedAtMs <= timeMs`.
  private func firstPositionAtOrBefore(timeMs: Int64, in indices: [Int], metas: [SnapshotMeta]) -> Int {
    var low = 0
    var high = indices.count
    while low < high {
      let mid = (low + high) / 2
      if metas[indices[mid]].startedAtMs > timeMs { low = mid + 1 } else { high = mid }
    }
    return low
  }

  private func lowerBound(in sorted: [Int], target: Int) -> Int {
    var low = 0
    var high = sorted.count
    while low < high {
      let mid = (low + high) / 2
      if sorted[mid] < target { low = mid + 1 } else { high = mid }
    }
    return low
  }
}
