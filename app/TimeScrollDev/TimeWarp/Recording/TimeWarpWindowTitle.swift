import AppKit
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

  /// Apps registered to open web pages, read once: a browser the catalogs don't know still puts
  /// page titles in its window titles, private windows included, so it is left out like the rest.
  private static let webBrowserBundleIds: Set<String> = {
    guard let page = URL(string: "https://example.com") else { return [] }
    return Set(NSWorkspace.shared.urlsForApplications(toOpen: page).compactMap { Bundle(url: $0)?.bundleIdentifier })
  }()

  static func isRecorded(bundleId: String, webBrowsers: Set<String> = webBrowserBundleIds) -> Bool {
    !skippedBundleIds.contains(bundleId) && TimeWarpBrowserCatalog.browser(forBundleId: bundleId) == nil
      && PrivateBrowsingCatalog.profile(forBundleId: bundleId) == nil
      && !webBrowsers.contains(bundleId)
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
