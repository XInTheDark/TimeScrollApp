import SwiftUI

/// Restoring moves windows, so it is its own step: what goes where, then confirm.
struct TimeWarpRestoreSheet: View {
  let windows: [TimeWarpWorkspace.Window]
  let displays: [TimeWarpDisplay]
  let onCancel: () -> Void
  let onRestore: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Restore Windows")
        .font(.headline)
      TimeWarpLayoutPreview(windows: windows, displays: displays)
        .frame(height: 220)
      Text("Closed windows are reopened and moved to these places. Other windows stay where they are.")
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button("Cancel", action: onCancel)
          .keyboardShortcut(.cancelAction)
        Button(windows.count == 1 ? "Restore 1 Window" : "Restore \(windows.count) Windows", action: onRestore)
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(16)
    .frame(width: 460)
  }
}
