import Foundation

/// Short descriptions of a Warp point. Pure, so it can be tested.
enum TimeWarpPointText {
  /// "5 windows · 12 items"; items are tabs, documents and folders.
  static func summary(windows: Int, items: Int) -> String {
    guard windows > 0 else { return "No windows saved" }
    let windowText = windows == 1 ? "1 window" : "\(windows) windows"
    guard items > 0 else { return windowText }
    return "\(windowText) · \(items == 1 ? "1 item" : "\(items) items")"
  }

  static func openResult(_ result: TimeWarpLauncher.Result) -> String {
    if result.wasAllOpen { return "Already open" }
    var parts: [String] = []
    if result.opened > 0 { parts.append(result.opened == 1 ? "Opened 1 item" : "Opened \(result.opened) items") }
    if result.alreadyOpen > 0 { parts.append("\(result.alreadyOpen) already open") }
    if result.notOpened > 0 { parts.append("\(result.notOpened) couldn’t be opened") }
    return parts.joined(separator: " · ")
  }

  static func restoreResult(_ result: TimeWarpWorkspaceRestorer.Result) -> String {
    if result.needsAccessibility { return "Restoring windows needs Accessibility access" }
    let total = result.restored + result.notRestored
    let windows = total == 1 ? "window" : "windows"
    return result.notRestored == 0 ? "Restored \(total) \(windows)" : "Restored \(result.restored) of \(total) \(windows)"
  }

  /// The name, or the date and time for a point without one.
  static func title(name: String, timeMs: Int64, timeText: (Int64) -> String = TimeWarpPointText.dateTime) -> String {
    name.isEmpty ? timeText(timeMs) : name
  }

  static func dateTime(_ ms: Int64) -> String {
    formatter.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000))
  }

  private static let formatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.setLocalizedDateFormatFromTemplate("EEEdMMMjm")
    return formatter
  }()
}
