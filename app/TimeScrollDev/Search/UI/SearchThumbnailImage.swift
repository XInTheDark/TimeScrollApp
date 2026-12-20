import AppKit

/// The picture and match positions of one thumbnail.
struct SearchThumbnailImage: @unchecked Sendable {
  let image: NSImage
  /// Matches inside `image`, in 0...1 with the origin at the top left.
  let matches: [CGRect]

  /// Long side of the frame a crop is cut from.
  static let framePixels: CGFloat = 960

  /// `cropAspect` crops around the best match; nil shows the whole screen. The picture is a copy
  /// of its own, at most `width` pixels wide, so a row doesn't keep the whole frame in memory.
  static func load(_ screen: SnapshotMeta, matcher: SearchTermMatcher, chrome: SearchChrome,
                   cropAspect: CGFloat?, includesMatches: Bool, width: CGFloat) async -> SearchThumbnailImage? {
    guard let frame = await frame(of: screen) else { return nil }
    return await Task.detached(priority: .userInitiated) {
      var rect = CGRect(origin: .zero, size: frame.size)
      guard let full = frame.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
      let boxes = includesMatches && !matcher.isEmpty
        ? (try? DB.shared.boxesWithText(for: screen.id, matchingContains: nil)) ?? [] : []
      let matches = SearchBoxMatcher.matches(in: boxes, matcher: matcher)
      let size = CGSize(width: full.width, height: full.height)
      var window = CGRect(origin: .zero, size: size)
      if let aspect = cropAspect, let best = SearchBoxMatcher.best(in: boxes, matcher: matcher, chrome: chrome) {
        window = SearchCrop.rect(around: best, image: size, aspect: aspect)
      }
      guard let cut = full.cropping(to: window), let small = copy(cut, maxWidth: width) else { return nil }
      return SearchThumbnailImage(image: NSImage(cgImage: small, size: CGSize(width: small.width, height: small.height)),
                                  matches: matches.map { within($0, window: window, image: size) })
    }.value
  }

  private static func copy(_ image: CGImage, maxWidth: CGFloat) -> CGImage? {
    let scale = min(1, maxWidth / CGFloat(image.width))
    let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
    let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }

  private static func topLeft(_ box: CGRect) -> CGRect {
    CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
  }

  private static func within(_ box: CGRect, window: CGRect, image: CGSize) -> CGRect {
    let flipped = topLeft(box)
    return CGRect(x: (flipped.minX * image.width - window.minX) / window.width,
                  y: (flipped.minY * image.height - window.minY) / window.height,
                  width: flipped.width * image.width / window.width,
                  height: flipped.height * image.height / window.height)
  }

  /// Through the shared thumbnail cache, which drops everything when the vault locks.
  @MainActor
  private static func frame(of screen: SnapshotMeta) async -> NSImage? {
    let url = URL(fileURLWithPath: screen.path)
    let video = ["mov", "mp4", "tse"].contains(url.pathExtension.lowercased())
    let image: NSImage? = await withCheckedContinuation { continuation in
      if video {
        ThumbnailCache.shared.hevcThumbnail(for: url, startedAtMs: screen.startedAtMs, maxPixel: framePixels) {
          continuation.resume(returning: $0)
        }
      } else {
        ThumbnailCache.shared.thumbnailAsync(for: url, maxPixel: framePixels) { continuation.resume(returning: $0) }
      }
    }
    if let image { return image }
    // The poster covers a segment still being written, and sealed images that aren't video.
    let poster = screen.thumbPath.map { URL(fileURLWithPath: $0) } ?? (video ? url : nil)
    guard let poster else { return nil }
    return await withCheckedContinuation { continuation in
      ThumbnailCache.shared.thumbnailAsync(for: poster, maxPixel: framePixels) { continuation.resume(returning: $0) }
    }
  }
}
