import AppKit
import ColorSync
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Resolves stable display keys, friendly names, and change-detection signatures for capture streams.
enum DisplayIdentity {
  /// Snapshot of ScreenCaptureKit display geometry used to detect hot-plug, resize, or arrangement changes.
  struct Signature: Hashable, Sendable {
    let displayID: CGDirectDisplayID
    let width: Int
    let height: Int
    let x: Int
    let y: Int
    let frameWidth: Int
    let frameHeight: Int

    init(display: SCDisplay) {
      displayID = display.displayID
      width = display.width
      height = display.height
      let frame = display.frame
      x = Int(frame.origin.x.rounded())
      y = Int(frame.origin.y.rounded())
      frameWidth = Int(frame.size.width.rounded())
      frameHeight = Int(frame.size.height.rounded())
    }
  }

  /// Reads localized display names from `NSScreen.screens` on the main actor.
  @MainActor
  static func currentScreenNames() -> [CGDirectDisplayID: String] {
    var names: [CGDirectDisplayID: String] = [:]
    let key = NSDeviceDescriptionKey("NSScreenNumber")
    for screen in NSScreen.screens {
      guard let number = screen.deviceDescription[key] as? NSNumber else { continue }
      let id = CGDirectDisplayID(number.uint32Value)
      let localized = screen.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
      if !localized.isEmpty {
        names[id] = localized
      }
    }
    return names
  }

  /// Stable identifier for `displayID`: CoreGraphics UUID first, then hardware vendor/model/serial,
  /// then direct display ID as a last resort.
  static func stableKey(for displayID: CGDirectDisplayID) -> String {
    if let uuid = CGDisplayCreateUUIDFromDisplayID(displayID) {
      let value = CFUUIDCreateString(nil, uuid.takeRetainedValue()) as String
      if !value.isEmpty { return value }
    }
    let vendor = CGDisplayVendorNumber(displayID)
    let model = CGDisplayModelNumber(displayID)
    let serial = CGDisplaySerialNumber(displayID)
    if vendor != 0 || model != 0 || serial != 0 {
      return "hw:\(vendor)-\(model)-\(serial)"
    }
    return "id:\(displayID)"
  }

  static func displayInfo(for display: SCDisplay,
                          screenNames: [CGDirectDisplayID: String],
                          fallbackIndex: Int,
                          nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> DisplayInfo {
    let id = display.displayID
    let bounds = CGDisplayBounds(id)
    let name = screenNames[id] ?? (id == CGMainDisplayID() ? "Main Display" : "Display \(fallbackIndex)")
    return DisplayInfo(key: stableKey(for: id),
                       displayID: id,
                       name: name,
                       bounds: bounds,
                       isMain: id == CGMainDisplayID(),
                       updatedAtMs: nowMs)
  }
}
