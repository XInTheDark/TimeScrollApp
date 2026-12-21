import SwiftUI

/// Whole screens side by side, for finding something by how it looks. Picking one opens it in the
/// list and preview.
struct SearchResultGrid: View {
  @ObservedObject var model: SearchResultsModel
  let matcher: SearchTermMatcher

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12)], spacing: 12) {
          ForEach(model.rows) { row in
            tile(row).id(row.id)
          }
          if !model.isExhausted {
            SearchLoadMoreFooter(model: model)
          }
        }
        .padding(12)
      }
      .onAppear { proxy.scrollTo(model.selectedID, anchor: .center) }
      .onChange(of: model.selectedID) { _, id in proxy.scrollTo(id) }
    }
  }

  private func tile(_ row: SearchRow) -> some View {
    let text = SearchRowText(row: row, appName: TimeWarpIcons.appName)
    return Button {
      model.select(row.id)
      model.layout = .list
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        SearchThumbnail(row: row, matcher: matcher, zooms: false, showsMatches: true)
          .aspectRatio(16 / 10, contentMode: .fit)
        Text(text.title).fontWeight(.semibold).lineLimit(1)
        HStack(spacing: 5) {
          SearchResultAppIcon(row: row, size: 14)
          Text(SearchResultListRow.line(text, row: row))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
          if let displayLabel = model.displayLabel(for: row.screens.first) {
            SearchDisplayBadge(label: displayLabel)
          }
        }
      }
      .padding(6)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
      .fill(row.id == model.selectedID ? Color.accentColor.opacity(0.25) : .clear))
  }
}
