import CoreGraphics
import Foundation

/// A captured display's durable identity, friendly name, and desktop geometry.
struct DisplayInfo: Identifiable, Hashable, Codable, Sendable {
  let key: String
  let displayID: UInt32?
  let name: String
  let bounds: CGRect
  let isMain: Bool
  let updatedAtMs: Int64

  var id: String { key }

  var hasValidBounds: Bool {
    bounds.width > 0 && bounds.height > 0 && bounds.origin.x.isFinite && bounds.origin.y.isFinite
  }

  /// The key history is filed under when all that is known is the display's id at the time.
  static func legacyKey(displayID: UInt32) -> String { "legacy:\(displayID)" }

  /// Parses the `-d<id>` display namespace from an existing HEVC segment filename.
  /// Matches stems such as `seg-2026-11-15-10-04-00-d69733382-a1b2c3d4.mov` or `.tse`.
  static func legacyDisplayKey(fromHEVCPath path: String) -> String? {
    let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    guard stem.hasPrefix("seg-") else { return nil }
    var searchStart = stem.startIndex
    while let range = stem.range(of: "-d", range: searchStart..<stem.endIndex) {
      let digitsStart = range.upperBound
      var digitsEnd = digitsStart
      while digitsEnd < stem.endIndex, stem[digitsEnd].isASCII, stem[digitsEnd].isNumber {
        digitsEnd = stem.index(after: digitsEnd)
      }
      if digitsEnd > digitsStart {
        let validBoundary = digitsEnd == stem.endIndex || stem[digitsEnd] == "-"
        if validBoundary {
          return "legacy:\(stem[digitsStart..<digitsEnd])"
        }
      }
      searchStart = range.upperBound
    }
    return nil
  }

  /// Orders displays in physical left-to-right, top-to-bottom desk arrangement.
  /// Displays without recorded bounds sort after positioned displays, main first, then by name and key.
  static func orderedPhysically(_ displays: [DisplayInfo]) -> [DisplayInfo] {
    displays.sorted { lhs, rhs in
      if lhs.hasValidBounds != rhs.hasValidBounds {
        return lhs.hasValidBounds
      }
      if lhs.hasValidBounds && rhs.hasValidBounds {
        if abs(lhs.bounds.minX - rhs.bounds.minX) > 1 {
          return lhs.bounds.minX < rhs.bounds.minX
        }
        if abs(lhs.bounds.minY - rhs.bounds.minY) > 1 {
          return lhs.bounds.minY < rhs.bounds.minY
        }
      }
      if lhs.isMain != rhs.isMain {
        return lhs.isMain
      }
      let nameCmp = lhs.name.localizedStandardCompare(rhs.name)
      if nameCmp != .orderedSame {
        return nameCmp == .orderedAscending
      }
      return lhs.key < rhs.key
    }
  }

  /// Produces unambiguous short labels for an already-ordered display list.
  /// Identical hardware names (e.g. dual identical monitors) get numbered suffixes.
  static func labels(for orderedDisplays: [DisplayInfo]) -> [String: String] {
    var counts: [String: Int] = [:]
    for display in orderedDisplays {
      let trimmed = display.name.trimmingCharacters(in: .whitespacesAndNewlines)
      let base = trimmed.isEmpty ? "Display" : trimmed
      counts[base, default: 0] += 1
    }
    var seen: [String: Int] = [:]
    var result: [String: String] = [:]
    for (index, display) in orderedDisplays.enumerated() {
      let trimmed = display.name.trimmingCharacters(in: .whitespacesAndNewlines)
      let base = trimmed.isEmpty ? "Display \(index + 1)" : trimmed
      if (counts[base] ?? 0) > 1 {
        let ordinal = seen[base, default: 0] + 1
        seen[base] = ordinal
        result[display.key] = "\(base) (\(ordinal))"
      } else {
        result[display.key] = base
      }
    }
    return result
  }
}
