import SwiftUI

/// Compact display badge shown on search results and preview headers when recordings span
/// multiple displays. Hugs short names tightly and truncates long monitor names cleanly.
struct SearchDisplayBadge: View {
  let label: String

  var body: some View {
    HStack(spacing: 3) {
      Image(systemName: "display")
        .font(.system(size: 9, weight: .medium))
      ViewThatFits(in: .horizontal) {
        Text(label)
          .font(.caption2)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
        Text(label)
          .font(.caption2)
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(width: 96, alignment: .leading)
      }
    }
    .foregroundStyle(.secondary)
    .padding(.horizontal, 5)
    .padding(.vertical, 1.5)
    .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.08)))
  }
}
