import SwiftUI

/// One result in the list: where the match is, what it is, what it says and when.
struct SearchResultListRow: View {
  let row: SearchRow
  let matcher: SearchTermMatcher
  let isSelected: Bool
  var displayLabel: String? = nil
  let onSelect: () -> Void
  let onOpen: () -> Void

  @State private var isHovering = false

  var body: some View {
    let text = SearchRowText(row: row, appName: TimeWarpIcons.appName)
    Button(action: onSelect) {
      HStack(alignment: .top, spacing: 10) {
        // Found by meaning without the words, the whole screen says more than any part of it.
        SearchThumbnail(row: row, matcher: matcher,
                        zooms: row.line.map { row.tier != 3 || $0.hasEveryWord } ?? false)
          .frame(width: 124, height: 78)
        VStack(alignment: .leading, spacing: 3) {
          Text(text.title)
            .fontWeight(.semibold)
            .lineLimit(1)
            .truncationMode(.tail)
          if let snippet = text.snippet {
            Text(SearchSnippetText.attributed(snippet, matcher: matcher))
              .font(.callout)
              .lineLimit(2)
          }
          meta(text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(7)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .simultaneousGesture(TapGesture(count: 2).onEnded { onOpen() })
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fill))
    .onHover { isHovering = $0 }
    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
  }

  private var fill: Color {
    if isSelected { return Color.accentColor.opacity(0.25) }
    return isHovering ? Color.primary.opacity(0.06) : .clear
  }

  private func meta(_ text: SearchRowText) -> some View {
    HStack(spacing: 5) {
      SearchResultAppIcon(row: row, size: 14)
      Text(Self.line(text, row: row))
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .layoutPriority(1)
      if let displayLabel {
        SearchDisplayBadge(label: displayLabel)
      }
    }
  }

  static func line(_ text: SearchRowText, row: SearchRow) -> String {
    var parts = [text.appName, SearchDateText.text(row.latestMs)]
    let visits = row.visitCount
    if visits > 1 { parts.append("\(visits) visits") }
    return parts.filter { !$0.isEmpty }.joined(separator: " · ")
  }
}
