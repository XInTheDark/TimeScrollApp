import SwiftUI

/// The screen at a Warp point, from capture's own frames. A pin when there is none.
struct TimeWarpPointThumbnail: View {
  let snapshot: SnapshotMeta?
  let maxPixel: Int

  var body: some View {
    if let snapshot {
      SearchResultThumbnailView(row: SearchResult(meta: snapshot), maxPixel: maxPixel)
        .id(snapshot.id)
    } else {
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(Color.secondary.opacity(0.12))
        .overlay(Image(systemName: "mappin").foregroundStyle(.secondary))
        .aspectRatio(16 / 10, contentMode: .fit)
    }
  }
}
