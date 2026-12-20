import Foundation

/// What a result is called and says. Pure, so it can be tested.
struct SearchRowText: Equatable {
  let title: String
  let appName: String
  /// The page's address or the file's path.
  let address: String?
  /// The matched line, else the address.
  let snippet: String?

  init(row: SearchRow, appName name: (String) -> String? = { _ in nil }, homeDirectory: String = NSHomeDirectory()) {
    let screen = row.screens.first
    let bundleId = screen?.appBundleId ?? row.item?.appBundleId
    appName = screen?.appName ?? bundleId.flatMap(name) ?? screen?.audioSourceKind?.displayName
      ?? bundleId ?? screen?.captureKind.displayName ?? ""
    if let item = row.item {
      let text = TimeWarpItemText(item: item.planItem, appName: name, homeDirectory: homeDirectory)
      title = text.title.isEmpty ? appName : text.title
      address = Self.address(of: item, home: homeDirectory)
    } else {
      title = screen?.audioSourceKind?.displayName ?? appName
      address = nil
    }
    let openOnly = row.screens.isEmpty ? "Open in \(appName)" : nil
    snippet = openOnly ?? row.line?.text ?? address
  }

  private static func address(of item: TimeWarpSearchHit, home: String) -> String? {
    switch item.kind {
    case .page: return TimeWarpLink.displayText(item.value)
    case .document, .folder:
      return item.value.hasPrefix(home + "/") ? "~" + item.value.dropFirst(home.count) : item.value
    case .window, .app, .warpPoint: return nil
    }
  }
}
