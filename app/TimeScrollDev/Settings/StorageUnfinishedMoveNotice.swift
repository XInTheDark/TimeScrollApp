import SwiftUI

/// Shown in Settings ▸ Storage while a move of the data to another folder is waiting to be
/// finished (see `StorageMoveRecovery`).
struct StorageUnfinishedMoveNotice: View {
  let onFinish: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("Moving your data to another folder didn’t finish. Recording is off until it does.",
            systemImage: "exclamationmark.triangle.fill")
        .symbolRenderingMode(.multicolor)
        .fixedSize(horizontal: false, vertical: true)
      Button("Finish Moving…", action: onFinish)
    }
  }
}
