/// How many results come from an app, for the app filter.
struct SearchAppCount: Identifiable, Equatable, Sendable {
  let bundleId: String
  let name: String
  let count: Int

  var id: String { bundleId }

  /// Most results first, then by name.
  static func counts(of rows: [SearchRow]) -> [SearchAppCount] {
    var counts: [String: (name: String, count: Int)] = [:]
    for row in rows {
      guard let bundleId = row.screens.first?.appBundleId ?? row.item?.appBundleId else { continue }
      let name = row.screens.first?.appName ?? counts[bundleId]?.name ?? bundleId
      counts[bundleId] = (name, (counts[bundleId]?.count ?? 0) + 1)
    }
    return counts.map { SearchAppCount(bundleId: $0.key, name: $0.value.name, count: $0.value.count) }
      .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }
}
