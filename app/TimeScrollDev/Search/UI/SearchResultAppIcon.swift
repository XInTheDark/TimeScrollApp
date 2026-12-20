import SwiftUI

/// The small icon beside a result's app name: the app's, or the microphone or speaker for audio.
struct SearchResultAppIcon: View {
  let row: SearchRow
  let size: CGFloat

  var body: some View {
    if let source = row.screens.first?.audioSourceKind {
      Image(systemName: source.systemImage)
        .font(.system(size: size * 0.8, weight: .semibold))
        .foregroundStyle(Color.accentColor)
        .frame(width: size, height: size)
    } else if let bundleId = row.screens.first?.appBundleId ?? row.item?.appBundleId {
      AppBundleIconView(bundleId: bundleId, size: size, cornerRadius: size / 4)
    }
  }
}
