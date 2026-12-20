import CoreGraphics

/// The part of a screen to show around a match, in pixels with the origin at the top left.
enum SearchCrop {
  /// Share of the screen's width a result's thumbnail shows.
  static let thumbnailShare: CGFloat = 0.32

  /// A window `share` of the image wide, in the shape `aspect` (width over height), around `box`
  /// (0...1, origin bottom left). It starts at the line's beginning when the match still fits, so
  /// the line can be read, and never leaves the image.
  static func rect(around box: CGRect, image: CGSize, aspect: CGFloat, share: CGFloat = thumbnailShare) -> CGRect {
    guard image.width > 0, image.height > 0, aspect > 0 else { return .zero }
    var width = image.width * share
    var height = width / aspect
    if height > image.height {
      height = image.height
      width = height * aspect
    }
    let left = box.minX * image.width
    let right = box.maxX * image.width
    let lead = width * 0.06
    // A line wider than the window is shown from its start; matches come early in most lines.
    let x = right - (left - lead) <= width || right - left > width ? left - lead : (left + right - width) / 2
    let middle = (1 - box.midY) * image.height
    return CGRect(x: min(max(0, x), image.width - width),
                  y: min(max(0, middle - height / 2), image.height - height),
                  width: width, height: height).integral
  }
}
