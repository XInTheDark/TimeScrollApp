import SwiftUI
import AppKit

struct TimelineResizeHandle: View {
    @State private var hovering = false

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color.clear)
                .frame(height: 14)

            Capsule(style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.22 : 0.12))
                .frame(width: 72, height: 5)
        }
        .contentShape(Rectangle())
        .onHover { isHovering in
            hovering = isHovering
            if isHovering {
                NSCursor.resizeUpDown.push()
            } else {
                NSCursor.pop()
            }
        }
        .onDisappear {
            if hovering {
                NSCursor.pop()
                hovering = false
            }
        }
    }
}
