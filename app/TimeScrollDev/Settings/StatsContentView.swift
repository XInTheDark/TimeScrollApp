import SwiftUI

/// The Stats pane's controls and numbers, with no data loading of its own.
struct StatsContentView: View {
  @Binding var windowIndex: Int
  let summary: StatsSummary
  let onRefresh: () -> Void

  private var windows: [StatsWindow] { StatsWindow.all }

  var body: some View {
    HStack {
      Spacer(minLength: 0)
      VStack(alignment: .leading, spacing: 14) {
        HStack(spacing: 12) {
          Slider(value: sliderValue, in: 0...Double(windows.count - 1), step: 1)
            .frame(maxWidth: 260)
          Text(windows[windowIndex].label)
            .font(.headline)
            .frame(width: 64, alignment: .leading)
        }
        Divider()
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
          row("Snapshots", summary.snapshotCount.formatted())
          row("Storage", StatsSummary.byteString(summary.storageBytes))
          if let databaseBytes = summary.databaseBytes {
            detailRow("Snapshots", StatsSummary.byteString(summary.snapshotBytes))
            detailRow("Database", StatsSummary.byteString(databaseBytes))
          }
          detailRow("Average snapshot", StatsSummary.byteString(summary.averageSnapshotBytes))
          row("Usage", StatsSummary.durationString(summary.usageSeconds))
        }
        HStack {
          Spacer()
          Button("Refresh", action: onRefresh)
            .keyboardShortcut(.init("r"), modifiers: [.command])
        }
      }
      .frame(maxWidth: 420)
      Spacer(minLength: 0)
    }
  }

  private func row(_ label: String, _ value: String) -> some View {
    GridRow {
      Text(label)
      Text(value).bold().monospacedDigit()
    }
  }

  /// A part of the row above it.
  private func detailRow(_ label: String, _ value: String) -> some View {
    GridRow {
      Text(label).padding(.leading, 14)
      Text(value).monospacedDigit()
    }
    .font(.footnote)
    .foregroundStyle(.secondary)
  }

  private var sliderValue: Binding<Double> {
    Binding(
      get: { Double(windowIndex) },
      set: { windowIndex = max(0, min(windows.count - 1, Int($0.rounded()))) }
    )
  }
}
