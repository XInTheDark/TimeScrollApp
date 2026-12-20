import SwiftUI

/// The Warp Points window: the list, and the selected point beside it.
struct TimeWarpPointsView: View {
  @ObservedObject var model: TimeWarpPointsModel

  var body: some View {
    Group {
      if model.points.isEmpty {
        emptyState
      } else {
        HStack(spacing: 0) {
          list
            .frame(width: 250)
          Divider()
          detail
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
    }
    .frame(minWidth: 680, minHeight: 440)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  private var list: some View {
    List(model.points, selection: $model.selectedId) { point in
      TimeWarpPointRow(point: point, loadSnapshot: model.loadSnapshot)
        .tag(point.id)
        .listRowSeparator(.hidden)
        .contextMenu {
          Button("Delete", role: .destructive) { model.delete(point) }
        }
    }
    .onDeleteCommand {
      if let point = model.selected { model.delete(point) }
    }
  }

  @ViewBuilder
  private var detail: some View {
    if let point = model.selected {
      TimeWarpPointDetailView(model: model, point: point)
        .id(point.id)
    }
  }

  private var emptyState: some View {
    VStack(spacing: 8) {
      Image(systemName: "mappin.and.ellipse")
        .font(.system(size: 32))
        .foregroundStyle(.secondary)
      Text("No Warp Points")
        .font(.headline)
      Text(TimeWarpSettings.warpPointShortcutEnabled()
             ? "Press ⌃⌥⌘W to save your windows."
             : "Choose Add Warp Point in the menu bar to save your windows.")
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
