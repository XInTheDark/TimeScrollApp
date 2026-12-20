import AppKit
import SwiftUI

/// A small floating window for a Warp point's name, with Save and Discard. It takes typing
/// without bringing TimeScroll to the front, so the app the user was in stays the one recorded.
@MainActor
final class TimeWarpPointPanel: NSPanel {
  private let model = TimeWarpPointNoteModel()
  private var onLeave: () -> Void = {}

  init() {
    super.init(contentRect: NSRect(x: 0, y: 0, width: TimeWarpPointNoteView.width, height: 96),
               styleMask: [.titled, .closable, .nonactivatingPanel],
               backing: .buffered, defer: true)
    title = "Add Warp Point"
    standardWindowButton(.miniaturizeButton)?.isHidden = true
    standardWindowButton(.zoomButton)?.isHidden = true
    isFloatingPanel = true
    level = .floating
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    isMovableByWindowBackground = true
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    let content = NSHostingView(rootView: TimeWarpPointNoteView(model: model))
    contentView = content
    setContentSize(content.fittingSize)
  }

  override var canBecomeKey: Bool { true }

  /// Shows the window for a Warp point that is being stored. Save or Return names it, Discard or
  /// Escape deletes it, and closing the window or clicking elsewhere keeps it with whatever was typed.
  func present(_ naming: TimeWarpPointNaming) {
    finish()
    model.text = ""
    model.summary = nil
    model.problem = nil
    model.onSave = { [weak self] name in
      naming.decide(.keep(name: name))
      self?.orderOut(nil)
    }
    model.onCancel = { [weak self] in
      naming.decide(.discard)
      self?.orderOut(nil)
    }
    onLeave = { [weak model] in naming.decide(.keep(name: model?.text ?? "")) }
    show()
    model.focusRequest &+= 1
  }

  /// Says why no Warp point was added. Any point still being named is kept.
  func present(problem: String) {
    finish()
    model.problem = problem
    model.onSave = { [weak self] _ in self?.orderOut(nil) }
    model.onCancel = { [weak self] in self?.orderOut(nil) }
    show()
  }

  private func show() {
    if let content = contentView { setContentSize(content.fittingSize) }
    if let screen = NSScreen.main {
      let frame = screen.visibleFrame
      setFrameOrigin(NSPoint(x: frame.midX - self.frame.width / 2, y: frame.maxY - frame.height * 0.28))
    }
    makeKeyAndOrderFront(nil)
  }

  func show(summary: String) {
    model.summary = summary
  }

  /// A new point replaces one still being named; the old one is kept.
  private func finish() {
    onLeave()
    onLeave = {}
  }

  override func cancelOperation(_ sender: Any?) {
    model.onCancel()
  }

  override func resignKey() {
    super.resignKey()
    finish()
    orderOut(nil)
  }
}
