import SwiftUI

/// Nothing found: says what is in the way and offers the next thing to try.
struct SearchEmptyState: View {
  let query: String
  let isFiltered: Bool
  let countWithoutFilters: String?
  let usesAI: Bool
  let canUseAI: Bool
  let onClearFilters: () -> Void
  let onSearchWithAI: () -> Void
  let onRemoveQuotes: () -> Void

  var body: some View {
    VStack(spacing: 10) {
      Text(query.isEmpty ? "No captures" : "No matches for “\(query)”")
        .font(.headline)
        .multilineTextAlignment(.center)
        .lineLimit(3)
      next
    }
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  @ViewBuilder private var next: some View {
    if isFiltered {
      if let count = countWithoutFilters {
        Text(count == "1" ? "1 match without filters" : "\(count) matches without filters")
          .foregroundStyle(.secondary)
      }
      Button("Clear Filters", action: onClearFilters)
        .buttonStyle(.borderedProminent)
    } else if query.contains("\"") {
      Button("Search without quotes", action: onRemoveQuotes)
        .buttonStyle(.borderedProminent)
    } else if !usesAI, canUseAI, !query.isEmpty {
      Button("Search with AI", action: onSearchWithAI)
        .buttonStyle(.borderedProminent)
    } else if !query.isEmpty {
      Text(usesAI ? "Try describing it differently." : "Try fewer or shorter words.")
        .foregroundStyle(.secondary)
    }
  }
}
