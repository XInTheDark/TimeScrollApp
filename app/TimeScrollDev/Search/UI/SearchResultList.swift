import SwiftUI

/// The results, one row each with its matches under it, and more to load at the end.
struct SearchResultList: View {
  @ObservedObject var model: SearchResultsModel
  let matcher: SearchTermMatcher
  let onShow: () -> Void
  let onExactWords: () -> Void

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 2) {
          if let count = model.exactWordCount {
            Button("\(count) with these exact words ›", action: onExactWords)
              .buttonStyle(.link)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 7)
              .padding(.bottom, 4)
          }
          ForEach(model.rows) { row in
            SearchResultListRow(row: row, matcher: matcher, isSelected: row.id == model.selectedID,
                                displayLabel: model.displayLabel(for: row.screens.first),
                                onSelect: { model.select(row.id) },
                                onOpen: { model.select(row.id); onShow() })
              .id(row.id)
            if row.matches.count > 1 {
              SearchResultMatchList(row: row, matcher: matcher, isExpanded: model.expandedIDs.contains(row.id),
                                    currentMatchID: row.id == model.selectedID ? model.selectedMatchID : nil,
                                    onToggle: { model.toggleMatches(of: row.id) },
                                    onShow: { model.showMatch($0.id, of: row.id) })
            }
          }
          if !model.isExhausted {
            SearchLoadMoreFooter(model: model)
          }
        }
        .padding(6)
      }
      .onAppear { proxy.scrollTo(model.selectedID, anchor: .center) }
      .onChange(of: model.selectedID) { _, id in proxy.scrollTo(id) }
      // Stepping through a result's listed matches keeps the one on show in view.
      .onChange(of: model.selectedMatchID) { _, match in
        guard let row = model.selected, model.expandedIDs.contains(row.id),
              let match = row.matches.first(where: { $0.id == match }) else { return }
        proxy.scrollTo(SearchResultMatchList.id(match, in: row))
      }
    }
  }
}
