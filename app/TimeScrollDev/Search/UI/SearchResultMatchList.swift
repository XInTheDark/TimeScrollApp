import SwiftUI

/// Under a result whose page says several different things with the words: how many, and, when
/// opened, each of them. Picking one shows the screen it was read from.
struct SearchResultMatchList: View {
  let row: SearchRow
  let matcher: SearchTermMatcher
  let isExpanded: Bool
  /// The match on show, when this is the selected result.
  let currentMatchID: Int64?
  let onToggle: () -> Void
  let onShow: (SearchMatch) -> Void

  /// Lines the list starts at, clear of the result's thumbnail corner.
  static let indent: CGFloat = 18

  static func id(_ match: SearchMatch, in row: SearchRow) -> String { "\(row.id)#\(match.id)" }

  var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      Button(action: onToggle) {
        HStack(spacing: 4) {
          Image(systemName: "chevron.right")
            .font(.caption2.weight(.semibold))
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
          Text("\(row.matches.count) matches")
            .font(.caption)
        }
        .foregroundStyle(.secondary)
        .padding(.vertical, 3)
        .padding(.horizontal, 7)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("\(row.matches.count) matches")
      .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
      if isExpanded {
        ForEach(row.matchesNewestFirst) { match in
          line(match).id(Self.id(match, in: row))
        }
      }
    }
    .padding(.leading, Self.indent)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func line(_ match: SearchMatch) -> some View {
    let isCurrent = match.id == currentMatchID
    return Button { onShow(match) } label: {
      VStack(alignment: .leading, spacing: 1) {
        Text(SearchSnippetText.attributed(match.line.text, matcher: matcher))
          .font(.callout)
          .lineLimit(2)
        Text(Self.caption(match))
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      .padding(.vertical, 4)
      .padding(.horizontal, 7)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
      .fill(isCurrent ? Color.accentColor.opacity(0.25) : .clear))
    .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
  }

  static func caption(_ match: SearchMatch, now: Date = Date()) -> String {
    let when = SearchDateText.text(match.latestMs, now: now)
    return match.screenCount > 1 ? "\(when) · \(match.screenCount) screens" : when
  }
}
