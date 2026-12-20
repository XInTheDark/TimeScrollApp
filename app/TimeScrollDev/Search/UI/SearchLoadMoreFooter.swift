import SwiftUI

/// The end of the results. Scrolling it into view loads more; while it stays in view after a load
/// (the matches made few rows), more is read only on request.
struct SearchLoadMoreFooter: View {
  @ObservedObject var model: SearchResultsModel

  var body: some View {
    Group {
      if model.isLoading {
        ProgressView().controlSize(.small)
      } else {
        Button("Load More") { model.loadMore() }
          .buttonStyle(.link)
      }
    }
    .frame(maxWidth: .infinity, minHeight: 18)
    .padding(8)
    // Once per time it comes into view, not each time a load ends.
    .onAppear { model.loadMore() }
  }
}
