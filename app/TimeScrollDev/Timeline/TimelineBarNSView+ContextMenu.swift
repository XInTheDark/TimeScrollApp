import AppKit

private final class TimelineJumpTarget {
    let timeMs: Int64
    let preferredCaptureKind: CaptureKind?
    let preferredDisplayKey: String?

    init(timeMs: Int64, preferredCaptureKind: CaptureKind?, preferredDisplayKey: String?) {
        self.timeMs = timeMs
        self.preferredCaptureKind = preferredCaptureKind
        self.preferredDisplayKey = preferredDisplayKey
    }
}

@MainActor
extension TimelineBarNSView {
    override func rightMouseDown(with event: NSEvent) {
        guard model != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        let t = timeAt(x: p.x)
        let preferredCaptureKind = trackLayout.preferredCaptureKind(at: p)
        let preferredDisplayKey = displayKey(at: p)
        let menu = NSMenu()
        let jump = NSMenuItem(title: "Jump to here", action: #selector(ctxJump(_:)), keyEquivalent: "")
        jump.representedObject = TimelineJumpTarget(timeMs: t,
                                                    preferredCaptureKind: preferredCaptureKind,
                                                    preferredDisplayKey: preferredDisplayKey)
        jump.target = self
        menu.addItem(jump)
        let moment = NSMenuItem(title: "Time Warp to This Moment…", action: #selector(ctxTimeWarpMoment(_:)), keyEquivalent: "")
        moment.representedObject = t
        moment.target = self
        menu.addItem(moment)
        if let session = session(at: p) {
            let warp = NSMenuItem(title: "Time Warp to This Session…", action: #selector(ctxTimeWarp(_:)), keyEquivalent: "")
            warp.representedObject = TimelineRange.covering(session.startMs, session.endMs)
            warp.target = self
            menu.addItem(warp)
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func ctxTimeWarp(_ sender: NSMenuItem) {
        if let range = sender.representedObject as? TimelineRange {
            TimeWarpWindowController.shared.present(range: range)
        }
    }

    @objc private func ctxTimeWarpMoment(_ sender: NSMenuItem) {
        if let timeMs = sender.representedObject as? Int64 {
            TimeWarpWindowController.shared.present(momentMs: timeMs)
        }
    }

    @objc private func ctxJump(_ sender: NSMenuItem) {
        if let target = sender.representedObject as? TimelineJumpTarget {
            onJump?(target.timeMs, target.preferredCaptureKind, target.preferredDisplayKey)
        }
    }
}
