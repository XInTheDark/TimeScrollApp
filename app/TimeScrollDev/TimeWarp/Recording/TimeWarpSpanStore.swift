import Foundation

/// The writes the recorder needs; `TimeWarpDeferredStore` provides them. Tests can substitute their own.
protocol TimeWarpSpanStore: AnyObject {
  /// Applies the changes together; returns an id for each that creates a record, nil otherwise.
  func timeWarpApply(_ writes: [TimeWarpWrite]) -> [Int64?]
  func timeWarpCloseAbandonedSpans()
  /// The database may be writable again: replay what was kept while it wasn't.
  func timeWarpFlush()
}

/// The database writes under a store. Both throw when the database can't be opened.
protocol TimeWarpDatabase: AnyObject {
  var timeWarpIsWritable: Bool { get }
  func timeWarpApply(_ writes: [TimeWarpWrite], resolving ids: inout [Int64: Int64]) throws -> [Int64?]
  func timeWarpCloseAbandonedSpans(excluding live: Set<Int64>) throws
}

extension DB: TimeWarpDatabase {}
