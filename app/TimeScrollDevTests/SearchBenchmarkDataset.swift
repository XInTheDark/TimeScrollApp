import Foundation
import SQLCipher
@testable import TimeScroll

/// 120,000 synthetic screens over 60 days in visits of 20 that read nearly alike, with Time Warp
/// records, kept in a folder so that old and new code can be timed on the same data.
enum SearchBenchmarkDataset {
  static let screens = 120_000
  static let screensPerVisit = 20
  static let days = 60
  private static let apps = ["com.apple.Safari", "com.apple.dt.Xcode", "com.apple.Notes", "com.apple.mail",
                             "com.apple.Preview", "com.tinyspeck.slackmacgap"]

  private struct Random: RandomNumberGenerator {
    var state: UInt64 = 0x2545_F491_4F6C_DD1D
    mutating func next() -> UInt64 {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      return state
    }
  }

  /// Points storage at `folder`, filling it first if it is empty.
  static func open(at folder: URL) async throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    DB.shared.close()
    await MainActor.run { StoragePaths.setStorageFolder(folder) }
    try DB.shared.openIfNeeded()
    if try DB.shared.latestMetas(limit: 1).isEmpty { try seed() }
  }

  private static func seed() throws {
    var random = Random()
    let words = (0..<3_000).map { index in
      String((0..<(3 + index % 7)).map { _ in "abcdefghijkmnpqrstuvwxy".randomElement(using: &random)! })
    }
    let sentence = { (random: inout Random) in (0..<8).map { _ in words.randomElement(using: &random)! }.joined(separator: " ") }
    // Newest visit ends now; visits are spread evenly back over the days.
    let visits = screens / screensPerVisit
    let spacing = Int64(days) * 86_400_000 / Int64(visits)
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    var spans: [TimeWarpWrite] = []
    var visit = 0
    while visit < visits {
      let block = visit..<min(visits, visit + 100)
      try DB.shared.onQueueSync {
        guard let db = DB.shared.db else { return }
        sqlite3_exec(db, "BEGIN;", nil, nil, nil)
        defer { sqlite3_exec(db, "COMMIT;", nil, nil, nil) }
        for index in block {
          spans.append(try seedVisit(index, start: now - Int64(visits - index) * spacing, random: &random, sentence: sentence))
        }
      }
      var ids: [Int64: Int64] = [:]
      _ = try DB.shared.timeWarpApply(spans, resolving: &ids)
      spans.removeAll(keepingCapacity: true)
      visit = block.upperBound
    }
  }

  private static func seedVisit(_ index: Int, start: Int64, random: inout Random,
                                sentence: (inout Random) -> String) throws -> TimeWarpWrite {
    let app = apps[index % apps.count]
    var lines = (0..<40).map { _ in sentence(&random) }
    if index % 10 < 3 { lines[7] += " report" }
    if index % 20 == 3 { lines[12] += " invoice" }
    if index % 50 == 7 { lines[2] = "quarterly sales by region \(index)" }
    if index % 2_000 == 11 { lines[20] += " zeppelin" }
    for offset in 0..<screensPerVisit {
      // One line changes from screen to screen, as typing or scrolling would.
      lines[30 + offset % 10] = sentence(&random)
      let time = start + Int64(offset) * 3_000
      let id = try DB.shared.insertSnapshot(startedAtMs: time, path: "/bench/\(time).heic", text: "",
                                            appBundleId: app, appName: String(app.split(separator: ".").last!),
                                            bytes: 100_000, format: "heic")
      try DB.shared.updateFTS(rowId: id, content: lines.joined(separator: "\n"))
    }
    let item = TimeWarpItem(kind: .page, value: "https://example.com/page/\(index % 900)", title: "Page \(index % 900)")
    let span = TimeWarpSpanStart(item: item, source: .front, appBundleId: app, startMs: start - 1_000)
    return .record(span, endMs: start + Int64(screensPerVisit) * 3_000, id: -Int64(index) - 1)
  }
}
