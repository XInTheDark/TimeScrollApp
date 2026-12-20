import SwiftUI

/// When the selected result was seen, and a way through its screens.
struct SearchVisitStrip: View {
  @ObservedObject var model: SearchResultsModel
  let row: SearchRow

  var body: some View {
    let visits = row.visits
    let current = visits.firstIndex { model.screenIndex < $0.firstScreen + $0.screenCount } ?? 0
    HStack(spacing: 8) {
      ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
          LazyHStack(spacing: 5) {
            ForEach(Array(visits.enumerated()), id: \.offset) { index, visit in
              chip(visit, isCurrent: index == current).id(index)
            }
          }
        }
        .frame(height: 24)
        .onChange(of: current) { _, index in proxy.scrollTo(index) }
      }
      if row.screens.count > 1 {
        stepper
      }
    }
  }

  private func chip(_ visit: SearchRow.Visit, isCurrent: Bool) -> some View {
    Button(SearchDateText.text(visit.endMs)) {
      model.showScreen(visit.firstScreen)
    }
    .buttonStyle(.bordered)
    .controlSize(.small)
    .tint(isCurrent ? Color.accentColor : nil)
    .help("\(SearchDateText.minutes(visit)) min, \(visit.screenCount == 1 ? "1 screen" : "\(visit.screenCount) screens")")
  }

  private var stepper: some View {
    HStack(spacing: 4) {
      Button { model.stepScreen(by: -1) } label: { Image(systemName: "chevron.left") }
        .disabled(model.screenIndex == 0)
        .help("Newer screen (←)")
        .accessibilityLabel("Newer screen")
      Text("Screen \(model.screenIndex + 1) of \(row.screens.count)")
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize()
      Button { model.stepScreen(by: 1) } label: { Image(systemName: "chevron.right") }
        .disabled(model.screenIndex >= row.screens.count - 1)
        .help("Older screen (→)")
        .accessibilityLabel("Older screen")
    }
    .buttonStyle(.bordered)
    .controlSize(.small)
  }
}
