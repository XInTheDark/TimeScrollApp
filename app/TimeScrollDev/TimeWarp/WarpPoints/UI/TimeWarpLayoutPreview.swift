import SwiftUI

/// The windows of a restore drawn where they will go, to scale.
struct TimeWarpLayoutPreview: View {
  let layout: TimeWarpRestoreLayout

  var body: some View {
    GeometryReader { proxy in
      let bounds = layout.bounds
      let scale = min(proxy.size.width / max(1, bounds.width), proxy.size.height / max(1, bounds.height))
      let inset = CGPoint(x: (proxy.size.width - bounds.width * scale) / 2, y: (proxy.size.height - bounds.height * scale) / 2)
      let place = { (rect: CGRect) in
        CGRect(x: inset.x + (rect.minX - bounds.minX) * scale, y: inset.y + (rect.minY - bounds.minY) * scale,
               width: rect.width * scale, height: rect.height * scale)
      }
      ZStack(alignment: .topLeading) {
        ForEach(layout.displays, id: \.uuid) { display in
          box(place(display.frame), fill: Color.secondary.opacity(0.10), stroke: Color.secondary.opacity(0.35), radius: 6)
        }
        // Back to front, as they will be stacked.
        ForEach(layout.windows.sorted { $0.id > $1.id }) { window in
          let rect = place(window.frame).insetBy(dx: 1, dy: 1)
          box(rect, fill: Color(nsColor: .controlBackgroundColor), stroke: Color.accentColor.opacity(0.7), radius: 4)
          AppBundleIconView(bundleId: window.appBundleId, size: max(10, min(28, rect.height * 0.5)), cornerRadius: 5)
            .position(x: rect.midX, y: rect.midY)
        }
      }
    }
    .accessibilityElement()
    .accessibilityLabel("Window layout")
  }

  private func box(_ rect: CGRect, fill: Color, stroke: Color, radius: CGFloat) -> some View {
    RoundedRectangle(cornerRadius: radius, style: .continuous)
      .fill(fill)
      .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(stroke, lineWidth: 1))
      .frame(width: max(0, rect.width), height: max(0, rect.height))
      .position(x: rect.midX, y: rect.midY)
  }
}
