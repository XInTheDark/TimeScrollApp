import ColorSync
import CoreGraphics
import Foundation

/// A display and where it sits, in global coordinates with a top-left origin.
struct TimeWarpDisplay: Codable, Equatable, Sendable {
  let uuid: String
  let frame: CGRect

  /// The displays now, the main one first.
  static func current() -> [TimeWarpDisplay] {
    var count: UInt32 = 0
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
    let main = CGMainDisplayID()
    return ids.prefix(Int(count)).sorted { a, _ in a == main }.map { id in
      let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
      return TimeWarpDisplay(uuid: uuid ?? String(id), frame: CGDisplayBounds(id))
    }
  }

  /// The display showing most of `rect`.
  static func containing(_ rect: CGRect, in displays: [TimeWarpDisplay]) -> TimeWarpDisplay? {
    func area(_ display: TimeWarpDisplay) -> CGFloat {
      let overlap = display.frame.intersection(rect)
      return overlap.isNull ? 0 : overlap.width * overlap.height
    }
    return displays.max { area($0) < area($1) }
  }
}
