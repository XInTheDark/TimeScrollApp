import CoreGraphics
import CoreVideo
import Foundation

/// Composites multiple displays into a single video frame for side-by-side timelapse export,
/// arranging monitors in their physical desk layout via `DisplayLayoutPlanner`.
enum TimelapseCompositeRenderer {
  /// Target video dimensions for a multi-display composite, scaled to `quality`.
  static func compositeSize(for displays: [DisplayInfo],
                            fallbackSingleWidth: Int,
                            fallbackSingleHeight: Int,
                            quality: TimelapseOptions.Quality) -> CGSize {
    let validBounds = displays.filter(\.hasValidBounds)
    let rawWidth: Int
    let rawHeight: Int
    if validBounds.count == displays.count, !validBounds.isEmpty {
      let union = validBounds.reduce(CGRect.null) { $0.union($1.bounds) }
      rawWidth = max(2, Int(union.width.rounded()))
      rawHeight = max(2, Int(union.height.rounded()))
    } else {
      let count = max(1, displays.count)
      let cols = count <= 3 ? count : Int(ceil(sqrt(Double(count))))
      let rows = Int(ceil(Double(count) / Double(cols)))
      rawWidth = max(2, fallbackSingleWidth * cols)
      rawHeight = max(2, fallbackSingleHeight * rows)
    }
    return quality.size(width: rawWidth, height: rawHeight)
  }

  static func draw(imagesByDisplayKey: [String: CGImage],
                   displays: [DisplayInfo],
                   timeMs: Int64,
                   timestamp: TimelapseOptions.Timestamp,
                   renderer: TimelapseRenderer,
                   into buffer: CVPixelBuffer) throws {
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let width = CVPixelBufferGetWidth(buffer)
    let height = CVPixelBufferGetHeight(buffer)
    guard let context = CGContext(
      data: CVPixelBufferGetBaseAddress(buffer),
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    ) else {
      throw TimelapseError.encoding
    }

    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    context.setFillColor(CGColor(gray: 0, alpha: 1))
    context.fill(bounds)

    var aspects: [String: CGFloat] = [:]
    for (key, img) in imagesByDisplayKey where img.height > 0 {
      aspects[key] = CGFloat(img.width) / CGFloat(img.height)
    }

    let margin = max(8, min(bounds.width, bounds.height) * 0.015)
    let spacing = max(6, min(bounds.width, bounds.height) * 0.012)
    let layouts = DisplayLayoutPlanner.layout(
      displays: displays,
      aspectRatios: aspects,
      in: bounds.size,
      insets: DisplayLayoutPlanner.EdgeInsets(top: margin, leading: margin, bottom: margin, trailing: margin),
      spacing: spacing
    )

    context.interpolationQuality = .high
    for tile in layouts {
      guard let image = imagesByDisplayKey[tile.id] else { continue }
      // Convert top-left layout coordinates to CoreGraphics bottom-left coordinates.
      let cgTile = CGRect(x: tile.rect.minX,
                          y: bounds.height - tile.rect.maxY,
                          width: tile.rect.width,
                          height: tile.rect.height)
      let scale = min(cgTile.width / CGFloat(max(1, image.width)),
                      cgTile.height / CGFloat(max(1, image.height)))
      let drawSize = CGSize(width: CGFloat(image.width) * scale,
                            height: CGFloat(image.height) * scale)
      let drawRect = CGRect(x: cgTile.minX + (cgTile.width - drawSize.width) / 2,
                            y: cgTile.minY + (cgTile.height - drawSize.height) / 2,
                            width: drawSize.width,
                            height: drawSize.height)
      context.draw(image, in: drawRect)
    }

    renderer.drawTimestamp(timeMs: timeMs, timestamp: timestamp, in: context, bounds: bounds)
  }
}
