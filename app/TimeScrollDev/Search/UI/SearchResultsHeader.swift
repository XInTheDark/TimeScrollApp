import SwiftUI

/// What was found, the filters, the order, list or grid, and close.
struct SearchResultsHeader: View {
  @ObservedObject var model: SearchResultsModel
  @Binding var filters: SearchFilters
  let showsMedia: Bool
  let onSort: (SearchCriteria.Sort) -> Void
  let onClose: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      HStack(spacing: 6) {
        Text(title)
          .fontWeight(.semibold)
          .lineLimit(1)
        if model.isLoading {
          ProgressView().controlSize(.small)
        }
      }
      .frame(minWidth: 96, alignment: .leading)
      SearchFilterMenus(filters: $filters, appCounts: model.appCounts, showsMedia: showsMedia,
                        displayLabels: model.displayLabelsByKey)
      Spacer(minLength: 8)
      if model.criteria?.trimmed.isEmpty == false { sortMenu }
      layoutButtons
      Button(action: onClose) { Image(systemName: "xmark") }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Close results")
        .accessibilityLabel("Close results")
    }
    .padding(.horizontal, 12)
    .frame(height: 42)
  }

  private var title: String {
    guard model.criteria?.trimmed.isEmpty == false else { return "Latest" }
    let count = model.rows.count
    if count == 0, model.isLoading { return "Searching" }
    let more = model.isExhausted ? "" : "+"
    return count == 1 && model.isExhausted ? "1 result" : "\(count)\(more) results"
  }

  private var sortMenu: some View {
    let current = model.criteria?.sort ?? .best
    return Menu(current.title) {
      ForEach(SearchCriteria.Sort.allCases, id: \.self) { sort in
        Toggle(sort.title, isOn: Binding(get: { sort == current }, set: { _ in onSort(sort) }))
      }
    }
    .menuStyle(.button)
    .fixedSize()
  }

  private var layoutButtons: some View {
    Picker("Layout", selection: $model.layout) {
      Image(systemName: "list.bullet").accessibilityLabel("List").tag(SearchResultsModel.Layout.list)
      Image(systemName: "square.grid.2x2").accessibilityLabel("Grid").tag(SearchResultsModel.Layout.grid)
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .fixedSize()
  }
}
