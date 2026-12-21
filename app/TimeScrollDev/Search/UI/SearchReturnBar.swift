import SwiftUI

/// Shown over the timeline while a search is open: back to the results, or on to the next one.
struct SearchReturnBar: View {
  @ObservedObject var model: SearchResultsModel
  let onBack: () -> Void
  /// Positive is further down the list.
  let onStep: (Int) -> Void
  let onClose: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Button(action: onBack) { Label("Results", systemImage: "chevron.left") }
        .buttonStyle(.borderedProminent)
        .help("Back to results (Esc)")
      Button { onStep(-1) } label: { Image(systemName: "chevron.up") }
        .disabled((model.selectedPosition ?? 0) == 0)
        .help("Previous result (⇧⌘G)")
        .accessibilityLabel("Previous result")
      Text("\((model.selectedPosition ?? 0) + 1) of \(model.rows.count)\(model.isExhausted ? "" : "+")")
        .monospacedDigit()
        .fixedSize()
      Button { onStep(1) } label: { Image(systemName: "chevron.down") }
        // At the last result read so far, the next one may still be unread.
        .disabled((model.selectedPosition ?? 0) >= model.rows.count - 1 && (model.isExhausted || model.isLoading))
        .help("Next result (⌘G)")
        .accessibilityLabel("Next result")
      if let row = model.selected {
        Text(SearchRowText(row: row, appName: TimeWarpIcons.appName).title)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      Spacer(minLength: 8)
      Button(action: onClose) { Image(systemName: "xmark") }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Close search")
        .accessibilityLabel("Close search")
    }
    .padding(.horizontal, 12)
    .frame(height: 38)
  }
}
