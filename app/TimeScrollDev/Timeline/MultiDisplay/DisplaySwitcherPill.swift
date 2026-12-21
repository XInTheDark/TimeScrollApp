import SwiftUI

/// Compact floating pill on the snapshot stage for switching between recorded displays
/// or viewing all active displays side by side at the current timestamp.
struct DisplaySwitcherPill: View {
  let frames: [ResolvedDisplayFrame]
  let mode: DisplayViewMode
  var compact: Bool = false
  let onSelectDisplay: (String) -> Void
  let onSelectAll: () -> Void

  var body: some View {
    HStack(spacing: 2) {
      ForEach(frames) { frame in
        let selected = mode == .single(frame.display.key)
        DisplayPillButton(isSelected: selected,
                          helpText: "\(frame.label) (press \(frame.shortcutNumber))",
                          accessibilityText: "\(frame.label), display \(frame.shortcutNumber)",
                          action: { onSelectDisplay(frame.display.key) }) {
          HStack(spacing: 5) {
            Text("\(frame.shortcutNumber)")
              .font(.system(size: 11, weight: .semibold, design: .rounded))
              .frame(width: 17, height: 17)
              .background(
                Circle().fill(selected ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.12))
              )
            if !compact {
              ClampedLabel(text: frame.label,
                           maxWidth: 148,
                           font: .system(size: 12, weight: selected ? .semibold : .medium))
            }
          }
        }
      }

      SnapshotToolbarDivider()

      let allSelected = mode == .all
      DisplayPillButton(isSelected: allSelected,
                        helpText: "Show all displays side by side (press 0)",
                        accessibilityText: "All displays",
                        action: onSelectAll) {
        HStack(spacing: 4) {
          Image(systemName: "rectangle.split.2x1")
            .font(.system(size: 12, weight: .medium))
          Text("All")
            .font(.system(size: 12, weight: allSelected ? .semibold : .medium))
            .fixedSize()
        }
      }
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 4)
    .snapshotToolbarSurface()
  }
}

/// Hugs text shorter than `maxWidth`, and truncates anything longer at `maxWidth`.
private struct ClampedLabel: View {
  let text: String
  let maxWidth: CGFloat
  let font: Font

  var body: some View {
    // The frame caps the ideal width; `fixedSize` then takes exactly that, so a long monitor name
    // cannot widen the pill however much room the stage offers.
    Text(text)
      .font(font)
      .lineLimit(1)
      .truncationMode(.tail)
      .frame(maxWidth: maxWidth, alignment: .leading)
      .fixedSize(horizontal: true, vertical: false)
  }
}

private struct DisplayPillButton<Label: View>: View {
  let isSelected: Bool
  let helpText: String
  let accessibilityText: String
  let action: () -> Void
  @ViewBuilder let label: () -> Label

  @State private var isHovering = false

  var body: some View {
    Button(action: action) {
      label()
        .foregroundStyle(Color(nsColor: .labelColor).opacity(isSelected ? 1.0 : 0.78))
        .padding(.horizontal, 8)
        .frame(minHeight: 26)
        // Circular ends, spelled out (a capsule is continuous by default): the outline of a
        // continuous capsule draws a short notch at each end.
        .background(Capsule(style: .circular).fill(backgroundColor))
        .overlay(Capsule(style: .circular)
          .strokeBorder(isSelected ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1))
        .contentShape(Capsule(style: .circular))
    }
    .buttonStyle(.plain)
    .onHover { isHovering = $0 }
    .help(helpText)
    .accessibilityLabel(accessibilityText)
    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
  }

  private var backgroundColor: Color {
    if isSelected {
      return Color.accentColor.opacity(0.22)
    }
    return isHovering ? Color.primary.opacity(0.08) : Color.clear
  }
}
