import AppKit
import Foundation
import XCTest
@testable import TimeScroll

/// Search over 120,000 screens. Opt-in with `TEST_RUNNER_TIMESCROLL_BENCHMARKS=1`;
/// `TEST_RUNNER_TIMESCROLL_BENCHMARK_DATASET` names a folder to keep the dataset in between runs.
final class SearchBenchmarks: XCTestCase {
  private var storageRoot: StorageRootSnapshot!
  private var folder: URL!
  private var keepsDataset = false

  override func setUp() async throws {
    let environment = ProcessInfo.processInfo.environment
    try XCTSkipUnless(environment["TIMESCROLL_BENCHMARKS"] == "1")
    let kept = environment["TIMESCROLL_BENCHMARK_DATASET"]
    keepsDataset = kept != nil
    folder = kept.map { URL(fileURLWithPath: $0) }
      ?? FileManager.default.temporaryDirectory.appendingPathComponent("search-bench-\(UUID().uuidString)")
    storageRoot = StorageRootSnapshot()
    try await SearchBenchmarkDataset.open(at: folder)
  }

  override func tearDown() async throws {
    storageRoot?.restore()
    if !keepsDataset, let folder { try? FileManager.default.removeItem(at: folder) }
  }

  private func report(_ name: String, _ value: Double, _ unit: String) {
    print(String(format: "BENCH %@ %.3f %@", name, value, unit))
    guard let path = ProcessInfo.processInfo.environment["TIMESCROLL_BENCHMARK_OUTPUT"] else { return }
    let line = "{\"name\":\"search_\(name)\",\"value\":\(value),\"unit\":\"\(unit)\"}\n"
    if let handle = FileHandle(forWritingAtPath: path) {
      handle.seekToEndOfFile()
      handle.write(Data(line.utf8))
      try? handle.close()
    } else {
      FileManager.default.createFile(atPath: path, contents: Data(line.utf8))
    }
  }

  private func median(_ runs: Int = 7, _ body: () async -> Void) async -> Double {
    var times: [Double] = []
    for _ in 0..<runs {
      let begin = DispatchTime.now().uptimeNanoseconds
      await body()
      times.append(Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000)
    }
    return times.sorted()[runs / 2]
  }

  private static func writeFrame(to url: URL) throws {
    let context = CGContext(data: nil, width: 2_880, height: 1_800, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 2_880, height: 1_800))
    let data = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
    try data.write(to: url)
  }

  private static let queries: [(String, SearchCriteria)] = [
    ("common_word", SearchCriteria(text: "report")),
    ("uncommon_word", SearchCriteria(text: "invoice")),
    ("rare_word", SearchCriteria(text: "zeppelin")),
    ("phrase", SearchCriteria(text: "sales by region")),
    ("no_match", SearchCriteria(text: "xylophonist")),
    ("latest", SearchCriteria()),
    ("one_app", SearchCriteria(text: "report", appBundleIds: ["com.apple.Notes"])),
    ("oldest", SearchCriteria(text: "report", sort: .oldest)),
  ]

  /// What the list shows first, and then everything read before it pauses.
  func testLoading() async {
    for (name, criteria) in Self.queries {
      var rows = 0
      let first = await median {
        rows = await SearchResultsLoader.live(criteria).nextChunk().rows.count
      }
      report("\(name)_first_rows", first, "ms")
      report("\(name)_first_row_count", Double(rows), "rows")
      let pass = await median(3) {
        let loader = SearchResultsLoader.live(criteria)
        var page = await loader.nextChunk()
        while !page.isExhausted, page.processed < SearchResultsModel.screensPerStep { page = await loader.nextChunk() }
        rows = page.rows.count
      }
      report("\(name)_first_pass", pass, "ms")
      report("\(name)_first_pass_row_count", Double(rows), "rows")
    }
  }

  /// Where the time of reading 1,152 matching screens goes: finding them, their text, the page
  /// each shows, and the line that matches.
  func testLoadingParts() async {
    for (name, word) in [("common_word", "report"), ("uncommon_word", "invoice"), ("rare_word", "zeppelin")] {
      let criteria = SearchCriteria(text: word)
      let live = SearchResultsLoader.liveDependencies(criteria)
      var metas: [SnapshotMeta] = []
      report("\(name)_parts_screens", await median(5) {
        metas = live.screens(word, 128, 0)
        metas += live.screens(word, 1_024, 128)
      }, "ms")
      report("\(name)_parts_screen_count", Double(metas.count), "screens")
      var texts: [Int64: String] = [:]
      report("\(name)_parts_texts", await median(5) { texts = live.texts(metas) }, "ms")
      report("\(name)_parts_pages", await median(5) {
        let fresh = SearchResultsLoader.liveDependencies(criteria)
        for meta in metas { _ = fresh.item(meta) }
      }, "ms")
      let matcher = criteria.matcher
      var found = 0
      report("\(name)_parts_lines", await median(5) {
        found = 0
        for meta in metas where SearchMatchedLine.find(in: texts[meta.id] ?? "", matcher: matcher) != nil { found += 1 }
      }, "ms")
      report("\(name)_parts_lines_found", Double(found), "screens")
      report("\(name)_parts_text_bytes", Double(texts.values.reduce(0) { $0 + $1.utf8.count }) / Double(max(1, texts.count)), "bytes")
    }
  }

  /// The work for each thumbnail beyond decoding it, and for the timeline's marks.
  func testPerRowAndPerFrame() async throws {
    let matcher = SearchCriteria(text: "sales region").matcher
    let boxes = (0..<150).map { index in
      DB.OCRBoxRow(text: index % 40 == 3 ? "quarterly sales by region" : "some other words on line \(index)",
                   rect: CGRect(x: 0.1, y: CGFloat(index) / 160, width: 0.4, height: 0.01))
    }
    let thumbnail = await median(15) {
      _ = SearchBoxMatcher.matches(in: boxes, matcher: matcher)
      _ = SearchBoxMatcher.best(in: boxes, matcher: matcher)
    }
    report("match_150_boxes", thumbnail, "ms")

    // The worst case for grouping: every screen reads differently, so each is its own row.
    let lines = (0..<1_024).map { index in
      "line about report number \(index) with several other words in it \(index % 7)"
    }
    report("group_1024_distinct_screens", await median(5) {
      var grouping = SearchGrouping()
      for (index, text) in lines.enumerated() {
        let line = SearchMatchedLine.find(in: text, matcher: matcher)
          ?? SearchMatchedLine(text: text, hasEveryWord: false, fingerprint: SearchLineFingerprint(lines: [text], at: 0))
        let screen = SnapshotMeta(id: Int64(index), startedAtMs: Int64(10_000 - index), endedAtMs: nil, path: "",
                                  appBundleId: "app", appName: nil, thumbPath: nil, captureKind: .screen,
                                  audioSourceKind: nil, audioAssetId: nil, audioDurationMs: nil)
        grouping.add(screen, item: nil, line: line, tier: 2)
        if index % 128 == 127 { _ = grouping.sorted(.best, byMeaning: false) }
      }
    }, "ms")

    // The worst case for one row: a single page whose every screen reads differently.
    let page = TimeWarpSearchHit(kind: .page, value: "https://chat.example/eng", title: nil, appBundleId: "app", lastSeenMs: 0)
    var listed = 0
    report("group_1024_matches_of_one_page", await median(5) {
      var grouping = SearchGrouping()
      for (index, text) in lines.enumerated() {
        let line = SearchMatchedLine.find(in: text, matcher: matcher)
          ?? SearchMatchedLine(text: text, hasEveryWord: false, fingerprint: SearchLineFingerprint(lines: [text], at: 0))
        let screen = SnapshotMeta(id: Int64(index), startedAtMs: Int64(10_000 - index), endedAtMs: nil, path: "",
                                  appBundleId: "app", appName: nil, thumbPath: nil, captureKind: .screen,
                                  audioSourceKind: nil, audioAssetId: nil, audioDurationMs: nil)
        grouping.add(screen, item: page, line: line, tier: 2)
        if index % 128 == 127 { _ = grouping.sorted(.best, byMeaning: false) }
      }
      listed = grouping.rows[0].matchesNewestFirst.count
    }, "ms")
    report("group_1024_matches_of_one_page_listed", Double(listed), "matches")

    // A thumbnail once its frame is cached: the boxes, the crop and the row's own copy of it.
    let picture = FileManager.default.temporaryDirectory.appendingPathComponent("bench-frame-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: picture) }
    try Self.writeFrame(to: picture)
    let screen = SnapshotMeta(id: 1, startedAtMs: 1, endedAtMs: nil, path: picture.path, appBundleId: nil, appName: nil,
                              thumbPath: nil, captureKind: .screen, audioSourceKind: nil, audioAssetId: nil, audioDurationMs: nil)
    let load = {
      await SearchThumbnailImage.load(screen, matcher: matcher, chrome: .none, cropAspect: 1.59,
                                      includesMatches: true, width: 248)
    }
    var thumbnailBytes = 0
    if let image = await load()?.image { thumbnailBytes = Int(image.size.width * image.size.height) * 4 }
    report("thumbnail_from_cached_frame", await median(15) { _ = await load() }, "ms")
    report("thumbnail_held_per_row", Double(thumbnailBytes) / 1_024, "KB")

    var rows: [SearchRow] = []
    for index in 0..<1_000 {
      var row = SearchRow(id: "\(index)", tier: 2, order: index)
      for screen in 0..<4 {
        row.insert(SnapshotMeta(id: Int64(index * 4 + screen), startedAtMs: Int64(index) * 5_000_000 + Int64(screen) * 600_000,
                                endedAtMs: nil, path: "", appBundleId: nil, appName: nil, thumbPath: nil, captureKind: .screen,
                                audioSourceKind: nil, audioAssetId: nil, audioDurationMs: nil))
      }
      rows.append(row)
    }
    var marks: [TimelineSearchMarks.Mark] = []
    report("marks_of_1000_rows", await median(15) { marks = TimelineSearchMarks.marks(of: rows) }, "ms")
    var placed = TimelineSearchMarks.empty
    report("place_4000_marks", await median(15) {
      placed = TimelineSearchMarks(marks: marks, loaded: 0...Int64.max / 2, x: { CGFloat($0 / 100_000) })
    }, "ms")
    let image = NSImage(size: NSSize(width: 1200, height: 120))
    image.lockFocus()
    report("draw_visible_marks", await median(15) {
      placed.draw(in: NSRect(x: 4_000, y: 0, width: 1_200, height: 120), top: 40, height: 120, selected: "100")
    }, "ms")
    image.unlockFocus()
  }
}
