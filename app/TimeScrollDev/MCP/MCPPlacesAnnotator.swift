import Foundation

/// Adds Time Warp's links, file paths and window titles to MCP results. Used only when the user
/// turned that on, since it sends more than the screen's text to the agent.
enum MCPPlacesAnnotator {
  static let maxMatches = 10

  /// The result row for one snapshot, with what was in front then.
  static func row(_ row: RowOut, include: Bool,
                  front: (Int64, String) -> TimeWarpSpanRecord? = { (try? DB.shared.timeWarpFrontItem(atMs: $0, appBundleId: $1)) ?? nil })
    -> MCPBridge.SearchRow {
    var result = MCPBridge.SearchRow(time: row.timeISO8601, app: row.app, ocrText: row.ocrText, imageJPEG: row.imageJPEG)
    result.link = TimeScrollLink.moment(row.startedAtMs)
    result.display = row.display
    guard include, let app = row.appBundleId, let record = front(row.startedAtMs, app) else { return result }
    result.place = place(kind: record.kind, value: record.value, title: record.title)
    return result
  }

  /// Pages and files whose address, path or title match, including ones no screen text found.
  static func matches(for request: MCPBridge.SearchRequest, include: Bool) -> [MCPBridge.Place]? {
    guard include, let text = request.query else { return nil }
    let query = TimeWarpSearchQuery(text, appBundleIds: request.apps ?? [], startMs: request.startMs, endMs: request.endMs)
    guard let hits = try? DB.shared.timeWarpSearch(query, limit: maxMatches), !hits.isEmpty else { return nil }
    let times = ISO8601DateFormatter()
    times.timeZone = .current
    return hits.compactMap { hit in
      var place = place(kind: hit.kind, value: hit.value, title: hit.title)
      place?.lastSeen = times.string(from: Date(timeIntervalSince1970: TimeInterval(hit.lastSeenMs) / 1000))
      return place
    }
  }

  static func place(kind: TimeWarpItemKind, value: String, title: String?) -> MCPBridge.Place? {
    switch kind {
    case .page: return MCPBridge.Place(url: value, title: title)
    case .document, .folder: return MCPBridge.Place(file: value)
    case .window: return MCPBridge.Place(window: value)
    case .app, .warpPoint: return nil
    }
  }
}
