import CoreGraphics
import Foundation

/// Positioned display tile inside a container rect (top-left origin).
struct DisplayTileLayout: Identifiable, Equatable, Sendable {
  let id: String
  let rect: CGRect
}

/// Computes side-by-side spatial rects for multi-display presentation (stage `All` view and
/// side-by-side timelapse export). Pure geometry so it can be thoroughly unit-tested.
enum DisplayLayoutPlanner {
  static func layout(displays: [DisplayInfo],
                     aspectRatios: [String: CGFloat] = [:],
                     in containerSize: CGSize,
                     insets: EdgeInsets = EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16),
                     spacing: CGFloat = 14) -> [DisplayTileLayout] {
    guard !displays.isEmpty, containerSize.width > 0, containerSize.height > 0 else { return [] }
    let available = CGRect(x: insets.leading,
                           y: insets.top,
                           width: max(1, containerSize.width - insets.leading - insets.trailing),
                           height: max(1, containerSize.height - insets.top - insets.bottom))

    if displays.count == 1 {
      let display = displays[0]
      let aspect = resolvedAspect(for: display, aspectRatios: aspectRatios)
      let fitted = aspectFit(aspect: aspect, in: available)
      return [DisplayTileLayout(id: display.key, rect: fitted)]
    }

    if canUseSpatialBounds(displays) {
      return spatialLayout(displays: displays, in: available, spacing: spacing)
    }
    return fallbackGridLayout(displays: displays, aspectRatios: aspectRatios, in: available, spacing: spacing)
  }

  struct EdgeInsets: Equatable, Sendable {
    let top: CGFloat
    let leading: CGFloat
    let bottom: CGFloat
    let trailing: CGFloat
  }

  private static func canUseSpatialBounds(_ displays: [DisplayInfo]) -> Bool {
    guard displays.allSatisfy(\.hasValidBounds) else { return false }
    // Reject overlapping/mirrored bounds where physical arrangement cannot separate tiles.
    for i in 0..<displays.count {
      for j in (i + 1)..<displays.count {
        let overlap = displays[i].bounds.intersection(displays[j].bounds)
        if !overlap.isNull && overlap.width > 2 && overlap.height > 2 {
          return false
        }
      }
    }
    return true
  }

  private static func spatialLayout(displays: [DisplayInfo],
                                    in available: CGRect,
                                    spacing: CGFloat) -> [DisplayTileLayout] {
    let union = displays.reduce(CGRect.null) { $0.union($1.bounds) }
    guard !union.isNull, union.width > 0, union.height > 0 else {
      return fallbackGridLayout(displays: displays, aspectRatios: [:], in: available, spacing: spacing)
    }

    let scale = min(available.width / union.width, available.height / union.height)
    let scaledWidth = union.width * scale
    let scaledHeight = union.height * scale
    let originX = available.minX + (available.width - scaledWidth) / 2
    let originY = available.minY + (available.height - scaledHeight) / 2

    // Inset each tile symmetrically so touching monitors show a clean gap without overlapping.
    let halfGap = spacing / 2
    return displays.map { display in
      let raw = CGRect(x: originX + (display.bounds.minX - union.minX) * scale,
                       y: originY + (display.bounds.minY - union.minY) * scale,
                       width: display.bounds.width * scale,
                       height: display.bounds.height * scale)
      let insetX = min(halfGap, max(0, (raw.width - 24) / 2))
      let insetY = min(halfGap, max(0, (raw.height - 24) / 2))
      let padded = raw.insetBy(dx: insetX, dy: insetY)
      let fitted = aspectFit(aspect: display.bounds.width / max(1, display.bounds.height), in: padded)
      return DisplayTileLayout(id: display.key, rect: fitted)
    }
  }

  private static func fallbackGridLayout(displays: [DisplayInfo],
                                         aspectRatios: [String: CGFloat],
                                         in available: CGRect,
                                         spacing: CGFloat) -> [DisplayTileLayout] {
    let count = displays.count
    let columns = count <= 3 ? count : Int(ceil(sqrt(Double(count))))
    let rows = Int(ceil(Double(count) / Double(columns)))

    let totalGapY = spacing * CGFloat(max(0, rows - 1))
    let rowHeight = max(1, (available.height - totalGapY) / CGFloat(rows))

    var result: [DisplayTileLayout] = []
    result.reserveCapacity(count)

    for rowIndex in 0..<rows {
      let start = rowIndex * columns
      let end = min(count, start + columns)
      let rowDisplays = Array(displays[start..<end])
      let aspects = rowDisplays.map { resolvedAspect(for: $0, aspectRatios: aspectRatios) }
      let totalAspect = aspects.reduce(0, +)
      let totalGapX = spacing * CGFloat(max(0, rowDisplays.count - 1))
      let usableWidth = max(1, available.width - totalGapX)

      // Fit the row proportionally by each display's aspect ratio so monitors share height cleanly.
      let heightForWidth = usableWidth / max(0.1, totalAspect)
      let tileHeight = min(rowHeight, heightForWidth)
      let rowContentWidth = tileHeight * totalAspect + totalGapX
      var cursorX = available.minX + (available.width - rowContentWidth) / 2
      let rowTop = available.minY + CGFloat(rowIndex) * (rowHeight + spacing) + (rowHeight - tileHeight) / 2

      for (index, display) in rowDisplays.enumerated() {
        let tileWidth = tileHeight * aspects[index]
        let rect = CGRect(x: cursorX, y: rowTop, width: tileWidth, height: tileHeight)
        result.append(DisplayTileLayout(id: display.key, rect: rect))
        cursorX += tileWidth + spacing
      }
    }

    return result
  }

  private static func resolvedAspect(for display: DisplayInfo, aspectRatios: [String: CGFloat]) -> CGFloat {
    if let explicit = aspectRatios[display.key], explicit.isFinite, explicit > 0.1 {
      return explicit
    }
    if display.hasValidBounds {
      return display.bounds.width / display.bounds.height
    }
    return 16.0 / 9.0
  }

  private static func aspectFit(aspect: CGFloat, in rect: CGRect) -> CGRect {
    guard rect.width > 0, rect.height > 0, aspect > 0 else { return rect }
    let containerAspect = rect.width / rect.height
    let width: CGFloat
    let height: CGFloat
    if aspect > containerAspect {
      width = rect.width
      height = rect.width / aspect
    } else {
      height = rect.height
      width = rect.height * aspect
    }
    return CGRect(x: rect.minX + (rect.width - width) / 2,
                  y: rect.minY + (rect.height - height) / 2,
                  width: width,
                  height: height)
  }
}
