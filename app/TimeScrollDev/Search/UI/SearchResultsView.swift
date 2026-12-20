import SwiftUI

/// Search results: a list beside a large preview, or a grid of screens.
struct SearchResultsView: View {
  /// What the surrounding window does for the results.
  struct Actions {
    var showInTimeline: () -> Void
    var close: () -> Void
    var sort: (SearchCriteria.Sort) -> Void
    var searchWithAI: () -> Void
    var searchExactWords: () -> Void
    var removeQuotes: () -> Void
  }

  @ObservedObject var model: SearchResultsModel
  @Binding var filters: SearchFilters
  let showsMedia: Bool
  let canUseAI: Bool
  let actions: Actions

  static let listWidth: CGFloat = 360

  var body: some View {
    VStack(spacing: 0) {
      SearchResultsHeader(model: model, filters: $filters, showsMedia: showsMedia,
                          onSort: actions.sort, onClose: actions.close)
      Divider()
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private var matcher: SearchTermMatcher {
    (model.criteria ?? SearchCriteria()).matcher
  }

  @ViewBuilder private var content: some View {
    if model.rows.isEmpty {
      if model.isLoading {
        Color.clear
      } else {
        empty
      }
    } else if model.layout == .grid {
      SearchResultGrid(model: model, matcher: matcher)
    } else {
      HStack(spacing: 0) {
        SearchResultList(model: model, matcher: matcher, onShow: actions.showInTimeline,
                         onExactWords: actions.searchExactWords)
          .frame(width: Self.listWidth)
        Divider()
        SearchPreviewPane(model: model, matcher: matcher, onShow: actions.showInTimeline)
      }
    }
  }

  private var empty: some View {
    SearchEmptyState(query: model.criteria?.trimmed ?? "",
                     isFiltered: model.criteria?.isFiltered == true,
                     countWithoutFilters: model.countWithoutFilters,
                     usesAI: model.criteria?.usesAI == true,
                     canUseAI: canUseAI,
                     onClearFilters: { filters = SearchFilters() },
                     onSearchWithAI: actions.searchWithAI,
                     onRemoveQuotes: actions.removeQuotes)
  }
}
