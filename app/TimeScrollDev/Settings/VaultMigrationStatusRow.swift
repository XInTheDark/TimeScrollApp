import SwiftUI

/// Security pane row reporting earlier recordings that are not encrypted yet.
struct VaultMigrationStatusRow: View {
  let message: String
  let canRetry: Bool
  let onRetry: () -> Void

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(message)
        .font(.footnote)
        .foregroundColor(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      if canRetry {
        Button("Try Again", action: onRetry)
          .controlSize(.small)
      }
    }
  }
}
