import SwiftUI

/// The selected result, large enough to tell whether it is the one.
struct SearchPreviewPane: View {
  @ObservedObject var model: SearchResultsModel
  let matcher: SearchTermMatcher
  let onShow: () -> Void

  var body: some View {
    VStack(spacing: 8) {
      if let row = model.selected {
        picture(row)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        if !row.screens.isEmpty {
          SearchVisitStrip(model: model, row: row)
        }
        SearchPreviewInfo(model: model, row: row, onShow: onShow)
      } else {
        Spacer()
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
  }

  @ViewBuilder private func picture(_ row: SearchRow) -> some View {
    if let screen = model.selectedScreen {
      if screen.captureKind == .audio {
        SearchAudioPreview(screen: screen, matcher: matcher)
          .id(screen.id)
      } else {
        SearchPreviewImage(model: model, screen: screen, matcher: matcher, chrome: SearchChrome(row.item))
      }
    } else {
      openOnly(row)
    }
  }

  /// A tab or window never in front, so no screen shows it.
  private func openOnly(_ row: SearchRow) -> some View {
    VStack(spacing: 10) {
      if let bundleId = row.item?.appBundleId {
        AppBundleIconView(bundleId: bundleId, size: 40, cornerRadius: 9)
      }
      Text(SearchRowText(row: row, appName: TimeWarpIcons.appName).title)
        .font(.headline)
        .multilineTextAlignment(.center)
        .lineLimit(2)
      Text("Not captured on screen")
        .foregroundStyle(.secondary)
    }
  }
}
