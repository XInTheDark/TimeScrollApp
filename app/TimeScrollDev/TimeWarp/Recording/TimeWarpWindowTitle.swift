import Foundation

/// Window titles stand in for apps that report no page or file, such as a chat or notes app.
/// Terminals are left out, since their titles can carry commands; browsers record pages instead.
enum TimeWarpWindowTitle {
  static let skippedBundleIds: Set<String> = [
    TimeWarpBrowserCatalog.terminalBundleId, TimeWarpBrowserCatalog.iTermBundleId,
    "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "org.alacritty",
    "com.github.wez.wezterm", "co.zeit.hyper", "com.raphaelamorim.rio",
    "com.apple.loginwindow", "com.apple.ScreenSaver.Engine",
  ]

  static func isRecorded(bundleId: String) -> Bool {
    !skippedBundleIds.contains(bundleId) && TimeWarpBrowserCatalog.browser(forBundleId: bundleId) == nil
      && PrivateBrowsingCatalog.profile(forBundleId: bundleId) == nil
  }

  /// The title without what changes while the window stays the same (spinners, unread counts,
  /// "Edited") or repeats the app's name. Nil when nothing is left.
  static func clean(_ raw: String?, appName: String?) -> String? {
    guard var title = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
    title = stripLeadingStatus(title)
    for pattern in [#"^[\(\[]\d+\+?[\)\]]\s*"#, #"\s[-–—|]\s\d+ new (items?|messages?)"#, #"\s[-–—]\sEdited$"#] {
      title = title.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
    }
    if let appName, !appName.isEmpty {
      for separator in [" - ", " — ", " – ", " | "] where title.hasSuffix(separator + appName) {
        title = String(title.dropLast(separator.count + appName.count))
      }
    }
    title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty, title.caseInsensitiveCompare(appName ?? "") != .orderedSame else { return nil }
    let limit = TimeWarpTitleCleaner.maxLength
    return title.count > limit ? String(title.prefix(limit)) + "…" : title
  }

  /// Progress and busy marks, including the braille frames of spinners.
  private static func stripLeadingStatus(_ title: String) -> String {
    let marks = Set("✳✶✻✽✢·•●○◐◓◑◒*⏳⌛")
    let rest = title.drop { character in
      marks.contains(character) || character.isWhitespace
        || character.unicodeScalars.allSatisfy { (0x2800...0x28FF).contains($0.value) }
    }
    return String(rest)
  }
}
