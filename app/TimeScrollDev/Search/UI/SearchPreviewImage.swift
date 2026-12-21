import SwiftUI
import AppKit

/// A screen with every match marked. Clicking it, or Space, zooms to the best match.
struct SearchPreviewImage: View {
  @ObservedObject var model: SearchResultsModel
  let screen: SnapshotMeta
  let matcher: SearchTermMatcher
  let chrome: SearchChrome

  /// Held arrow keys pass screens faster than they can be read; those are not loaded.
  private static let settleNanoseconds: UInt64 = 70_000_000

  @State private var image: NSImage?
  @State private var rects: [CGRect] = []
  @State private var focus: CGRect?
  @State private var isUnavailable = false

  var body: some View {
    ZStack {
      if let image {
        ZoomableImageView(image: image, rects: rects, focus: model.isZoomed ? focus ?? Self.middle : nil,
                          onClick: { model.isZoomed.toggle() })
      } else if isUnavailable {
        Text("Frame unavailable").foregroundStyle(.secondary)
      } else {
        ProgressView().controlSize(.small)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task(id: LoadKey(screen: screen.id, matcher: matcher)) { await load() }
  }

  private struct LoadKey: Hashable {
    let screen: Int64
    let matcher: SearchTermMatcher
  }

  /// Where to zoom when there is no match to go to.
  private static let middle = CGRect(x: 0.4, y: 0.45, width: 0.2, height: 0.1)

  private func load() async {
    try? await Task.sleep(nanoseconds: image == nil ? 0 : Self.settleNanoseconds)
    guard !Task.isCancelled else { return }
    // The screen before this one failing says nothing about this one.
    isUnavailable = false
    let screen = screen, matcher = matcher, chrome = chrome
    let showsHighlights = SettingsStore.shared.showHighlights
    let loaded = await Task.detached(priority: .userInitiated) {
      let boxes = showsHighlights && !matcher.isEmpty
        ? (try? DB.shared.boxesWithText(for: screen.id, matchingContains: nil)) ?? [] : []
      return LoadedPreview(image: SnapshotFrameImage.load(path: screen.path, startedAtMs: screen.startedAtMs),
                           rects: SearchBoxMatcher.matches(in: boxes, matcher: matcher),
                           focus: SearchBoxMatcher.best(in: boxes, matcher: matcher, chrome: chrome))
    }.value
    guard !Task.isCancelled else { return }
    // Never leave the previous screen under this one's time.
    image = loaded.image
    rects = loaded.rects
    focus = loaded.focus
    isUnavailable = loaded.image == nil
  }

  private struct LoadedPreview: @unchecked Sendable {
    let image: NSImage?
    let rects: [CGRect]
    let focus: CGRect?
  }
}
