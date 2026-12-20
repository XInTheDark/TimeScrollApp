import AppKit

/// Where a search's matches fall on the timeline: a line through the tracks for each visit, with a
/// dot underneath to click.
struct TimelineSearchMarks {
  struct Mark: Equatable {
    let timeMs: Int64
    let rowID: String
    /// Index into that result's screens.
    let screenIndex: Int
  }

  static let dotRadius: CGFloat = 3
  static let hitSlop: CGFloat = 4
  /// Room under the tracks the dots sit in.
  static let dotInset: CGFloat = 6

  /// Positions, ascending, with the marks they stand for.
  let xs: [CGFloat]
  let marks: [Mark]

  /// One mark per visit of each result.
  static func marks(of rows: [SearchRow]) -> [Mark] {
    rows.flatMap { row in
      row.visits.map { Mark(timeMs: $0.endMs, rowID: row.id, screenIndex: $0.firstScreen) }
    }
  }

  /// `loaded` is the time range the timeline has rows for; marks outside it have no place.
  init(marks: [Mark], loaded: ClosedRange<Int64>?, x: (Int64) -> CGFloat) {
    let placed = loaded.map { range in
      marks.filter { range.contains($0.timeMs) }.map { (x($0.timeMs), $0) }.sorted { $0.0 < $1.0 }
    } ?? []
    xs = placed.map(\.0)
    self.marks = placed.map(\.1)
  }

  static let empty = TimelineSearchMarks(marks: [], loaded: nil, x: { _ in 0 })

  func indices(from minX: CGFloat, to maxX: CGFloat) -> Range<Int> {
    let lower = firstIndex(atOrAfter: minX)
    let upper = firstIndex(atOrAfter: maxX + .ulpOfOne)
    return lower..<max(lower, upper)
  }

  /// The mark whose dot is under `point` in a view `height` tall, the nearest when dots overlap.
  func hit(_ point: NSPoint, height: CGFloat) -> Mark? {
    let reach = Self.dotRadius + Self.hitSlop
    guard abs(point.y - (height - Self.dotInset)) <= reach else { return nil }
    let range = indices(from: point.x - reach, to: point.x + reach)
    return range.min { abs(xs[$0] - point.x) < abs(xs[$1] - point.x) }.map { marks[$0] }
  }

  /// Draws what is visible; the selected result's marks stand out.
  func draw(in visible: NSRect, top: CGFloat, height: CGFloat, selected: String?) {
    let dotY = height - Self.dotInset
    for index in indices(from: visible.minX - Self.dotRadius, to: visible.maxX + Self.dotRadius) {
      let isSelected = marks[index].rowID == selected
      NSColor.systemYellow.withAlphaComponent(isSelected ? 1 : 0.5).setFill()
      let width: CGFloat = isSelected ? 2 : 1
      NSRect(x: xs[index] - width / 2, y: top, width: width, height: max(0, dotY - top)).fill()
      let radius = Self.dotRadius + (isSelected ? 1 : 0)
      NSBezierPath(ovalIn: NSRect(x: xs[index] - radius, y: dotY - radius, width: radius * 2, height: radius * 2)).fill()
    }
  }

  private func firstIndex(atOrAfter value: CGFloat) -> Int {
    var low = 0, high = xs.count
    while low < high {
      let mid = (low + high) / 2
      if xs[mid] < value { low = mid + 1 } else { high = mid }
    }
    return low
  }
}
