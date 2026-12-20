import SwiftUI
import AppKit

/// A result's thumbnail: the screen cropped around the match, so look-alike screens can be told
/// apart; the whole screen when there is no match to point at.
struct SearchThumbnail: View {
  let row: SearchRow
  let matcher: SearchTermMatcher
  /// Whether to zoom in on the words; off for results found by meaning.
  let zooms: Bool
  var showsMatches = false

  @State private var image: SearchThumbnailImage?
  @Environment(\.displayScale) private var displayScale

  private struct LoadKey: Hashable {
    let screen: Int64
    let zooms: Bool
    let matcher: SearchTermMatcher
  }

  var body: some View {
    GeometryReader { space in
      ZStack {
        Color.secondary.opacity(0.08)
        if let screen = row.screens.first, screen.captureKind == .screen {
          if let image {
            content(image, in: space.size)
          }
        } else {
          placeholder
        }
      }
      .frame(width: space.size.width, height: space.size.height)
      .clipped()
      .task(id: loadKey) { await load(into: space.size) }
      // Only the rows on screen hold a picture.
      .onDisappear { image = nil }
    }
    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 1))
  }

  private var loadKey: LoadKey {
    LoadKey(screen: row.matchedScreenId ?? row.screens.first?.id ?? 0, zooms: zooms, matcher: matcher)
  }

  /// Where there is no screen to show: audio, and tabs only ever open.
  @ViewBuilder private var placeholder: some View {
    if let source = row.screens.first?.audioSourceKind {
      Image(systemName: source.systemImage)
        .font(.system(size: 22, weight: .semibold))
        .foregroundStyle(Color.accentColor)
    } else if let bundleId = row.item?.appBundleId {
      AppBundleIconView(bundleId: bundleId, size: 30, cornerRadius: 7)
    }
  }

  private func content(_ image: SearchThumbnailImage, in size: CGSize) -> some View {
    // The whole screen is letterboxed; a crop already has the view's shape.
    let scale = min(size.width / image.image.size.width, size.height / image.image.size.height)
    let shown = CGSize(width: image.image.size.width * scale, height: image.image.size.height * scale)
    // An overlay, so a line running past a crop can't widen or shift the picture.
    return Image(nsImage: image.image)
      .resizable()
      .frame(width: shown.width, height: shown.height)
      .overlay(alignment: .topLeading) { highlights(image.matches, in: shown) }
      .clipped()
  }

  private func highlights(_ matches: [CGRect], in size: CGSize) -> some View {
    ZStack(alignment: .topLeading) {
      ForEach(Array(matches.enumerated()), id: \.offset) { _, rect in
        Rectangle()
          .fill(Color.yellow.opacity(0.4))
          .frame(width: max(2, rect.width * size.width), height: max(2, rect.height * size.height))
          .offset(x: rect.minX * size.width, y: rect.minY * size.height)
      }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
  }

  private func load(into size: CGSize) async {
    guard let screen = row.screens.first(where: { $0.id == row.matchedScreenId }) ?? row.screens.first,
          screen.captureKind == .screen else { return }
    // With highlight boxes off, thumbnails are the plain screen.
    let highlights = SettingsStore.shared.showHighlights
    let loaded = await SearchThumbnailImage.load(screen, matcher: matcher, chrome: SearchChrome(row.item),
                                                 cropAspect: zooms && highlights ? size.width / max(1, size.height) : nil,
                                                 includesMatches: highlights && (showsMatches || zooms),
                                                 width: size.width * displayScale)
    guard !Task.isCancelled else { return }
    image = loaded
  }
}
