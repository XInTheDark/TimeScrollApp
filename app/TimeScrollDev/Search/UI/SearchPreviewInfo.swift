import SwiftUI
import AppKit

/// What the previewed screen is, and what can be done with it.
struct SearchPreviewInfo: View {
  @ObservedObject var model: SearchResultsModel
  let row: SearchRow
  let onShow: () -> Void

  var body: some View {
    let text = SearchRowText(row: row, appName: TimeWarpIcons.appName)
    HStack(alignment: .bottom, spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        Text(text.title)
          .fontWeight(.semibold)
          .lineLimit(1)
          .truncationMode(.middle)
        HStack(spacing: 5) {
          SearchResultAppIcon(row: row, size: 14)
          Text("\(text.appName) · \(when)")
            .lineLimit(1)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        if let address = text.address {
          Text(address)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      actions(text)
        .fixedSize()
    }
  }

  private var when: String {
    guard let screen = model.selectedScreen else { return SearchDateText.text(row.latestMs) }
    return SearchDateText.text(screen.startedAtMs)
  }

  @ViewBuilder private func actions(_ text: SearchRowText) -> some View {
    HStack(spacing: 6) {
      if !row.screens.isEmpty {
        Button("Show in Timeline ↩", action: onShow)
          .buttonStyle(.borderedProminent)
      }
      if let item = row.item {
        Button(SearchOpenAction.title(item, isOnlyAction: row.screens.isEmpty)) { SearchOpenAction.open(item) }
      }
      Menu("Copy") {
        if let screen = model.selectedScreen {
          Button("Copy Text") { SnapshotActions.copyText(snapshotId: screen.id) }
          if screen.captureKind == .screen {
            Button("Copy Image") { SearchOpenAction.copyImage(screen) }
          }
        }
        if let item = row.item, item.kind != .window {
          Button("Copy Address") { SearchOpenAction.copy(item.value) }
        }
      }
      .menuStyle(.button)
      .fixedSize()
    }
  }
}
