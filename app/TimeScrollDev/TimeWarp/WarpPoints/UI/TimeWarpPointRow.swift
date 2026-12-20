import SwiftUI

/// One Warp point in the list: its screen, name and size.
struct TimeWarpPointRow: View {
  let point: TimeWarpSavedPoint
  let loadSnapshot: @Sendable (Int64) -> SnapshotMeta?
  @State private var snapshot: SnapshotMeta?

  var body: some View {
    HStack(spacing: 10) {
      TimeWarpPointThumbnail(snapshot: snapshot, maxPixel: 160)
        .frame(width: 56)
      VStack(alignment: .leading, spacing: 2) {
        Text(point.title)
          .lineLimit(1)
          .truncationMode(.tail)
        Text(subtitle)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, 4)
    // Loaded as the row appears, so a long list reads only what is in view.
    .task(id: point.id) {
      let load = loadSnapshot, time = point.timeMs
      snapshot = await Task.detached(priority: .utility) { load(time) }.value
    }
  }

  /// When for a named point; how much for one already titled by its time.
  private var subtitle: String {
    point.name.isEmpty
      ? TimeWarpPointText.summary(windows: point.windowCount, items: point.itemCount)
      : TimeWarpPointText.dateTime(point.timeMs)
  }
}
