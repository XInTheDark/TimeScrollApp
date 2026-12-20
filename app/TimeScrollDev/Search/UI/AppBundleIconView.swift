import SwiftUI
import AppKit

/// An app's icon by bundle id, loaded once and cached.
struct AppBundleIconView: View {
    let bundleId: String
    let size: CGFloat
    let cornerRadius: CGFloat

    @State private var icon: NSImage? = nil
    /// The app `icon` was asked for; a load that finishes for an earlier one is ignored.
    @State private var requested: String?

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.secondary.opacity(0.14))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: bundleId) { load() }
    }

    private func load() {
        let bundleId = bundleId
        requested = bundleId
        icon = AppIconCache.shared.cachedIcon(for: bundleId)
        guard icon == nil else { return }
        AppIconCache.shared.loadIconAsync(for: bundleId) { loaded in
            if requested == bundleId { icon = loaded }
        }
    }
}
