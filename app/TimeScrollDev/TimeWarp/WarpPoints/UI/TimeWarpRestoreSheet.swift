import SwiftUI

/// Restoring moves windows, so it is its own step: what goes where, then confirm.
struct TimeWarpRestoreSheet: View {
  let layout: TimeWarpRestoreLayout
  let onCancel: () -> Void
  let onRestore: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Restore Windows")
        .font(.headline)
      TimeWarpLayoutPreview(layout: layout)
        .frame(height: 220)
      Text("Windows are moved to these places, and closed ones are reopened first. Windows of other apps stay where they are.")
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button("Cancel", action: onCancel)
          .keyboardShortcut(.cancelAction)
        Button(layout.windows.count == 1 ? "Restore 1 Window" : "Restore \(layout.windows.count) Windows", action: onRestore)
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(16)
    .frame(width: 460)
  }
}
