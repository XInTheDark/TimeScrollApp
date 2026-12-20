import Foundation
import SQLCipher
import Testing
@testable import TimeScroll

/// Benchmarks of the MCP `get_activity` tool on a synthetic history: 45 days of 10 active hours,
/// one capture every 5 s (324,000 captures), and 50,000 Time Warp records in the range. Opt-in:
/// run with `TEST_RUNNER_TIMESCROLL_BENCHMARKS=1`. Timings are reported, not gated. Sessions come
/// from `ActivitySessionProvider`, which reads `DB.shared` and is measured by `SessionBenchmarks`;
/// here they are empty. With `TIMESCROLL_BENCHMARK_OUTPUT` set, results are also written there as JSON.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TIMESCROLL_BENCHMARKS"] == "1"))
final class MCPActivityBenchmarks {
  private static let days = 45
  private static let dayMs: Int64 = 86_400_000
  private static let start = SummaryTestTime.ms(2026, 1, 1)
  private let database: SummaryTestDatabase

  init() throws {
    database = try SummaryTestDatabase()
  }

  /// Counts and times the writes a call makes: capture inserts wait behind each one.
  private final class TimedDatabase: SummaryDatabase, @unchecked Sendable {
    let base: SummaryTestDatabase
    var writes = 0
    var longestWriteMs = 0.0
    var totalWriteMs = 0.0
    init(_ base: SummaryTestDatabase) { self.base = base }

    func read<T>(_ body: (OpaquePointer) throws -> T) throws -> T { try base.read(body) }
    func texts(ids: [Int64]) throws -> [Int64: String] { try base.texts(ids: ids) }
    func write<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
      let began = DispatchTime.now().uptimeNanoseconds
      defer {
        let ms = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6
        writes += 1
        totalWriteMs += ms
        longestWriteMs = max(longestWriteMs, ms)
      }
      return try base.write(body)
    }
    func reset() { writes = 0; longestWriteMs = 0; totalWriteMs = 0 }
  }

  private func report(_ name: String, _ value: Double, _ unit: String) {
    print(String(format: "BENCH %@ %.3f %@", name, value, unit))
    guard let path = ProcessInfo.processInfo.environment["TIMESCROLL_BENCHMARK_OUTPUT"] else { return }
    let line = "{\"name\":\"\(name)\",\"value\":\(value),\"unit\":\"\(unit)\"}\n"
    if let handle = FileHandle(forWritingAtPath: path) {
      handle.seekToEndOfFile()
      handle.write(Data(line.utf8))
      try? handle.close()
    } else {
      FileManager.default.createFile(atPath: path, contents: Data(line.utf8))
    }
  }

  private func milliseconds(_ body: () -> Void) -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    body()
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
  }

  private func medianMs(runs: Int, _ body: () -> Void) -> Double {
    (0..<runs).map { _ in milliseconds(body) }.sorted()[runs / 2]
  }

  private func insertHistory() {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    sqlite3_prepare_v2(database.db, "INSERT INTO ts_snapshot(started_at_ms, app_bundle_id, app_name) VALUES(?, ?, ?);", -1, &stmt, nil)
    var random = SessionFixture.Random(seed: 23)
    let apps = (0..<40).map { "com.example.application\($0)" }
    database.exec("BEGIN;")
    for dayIndex in 0..<Self.days {
      let todaysApps = (0..<12).map { _ in apps[Int(random.next() % UInt64(apps.count))] }
      var time = Self.start + Int64(dayIndex) * Self.dayMs + 8 * 3_600_000
      var app = todaysApps[0]
      for capture in 0..<7_200 {
        if capture % 24 == 0 { app = todaysApps[Int(random.next() % UInt64(todaysApps.count))] }
        sqlite3_reset(stmt)
        sqlite3_bind_int64(stmt, 1, time)
        sqlite3_bind_text(stmt, 2, app, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, app, -1, SQLITE_TRANSIENT)
        _ = sqlite3_step(stmt)
        time += 5_000
      }
    }
    database.exec("COMMIT;")
  }

  /// As many records as one Time Warp range read returns at most, over 2,000 pages and files.
  private func placeRecords(fromMs: Int64, toMs: Int64) -> [TimeWarpSpanRecord] {
    var random = SessionFixture.Random(seed: 5)
    let step = max(1, (toMs - fromMs) / Int64(DB.timeWarpRangeRowLimit))
    return (0..<DB.timeWarpRangeRowLimit).map { index in
      let item = Int(random.next() % 2_000)
      let start = fromMs + Int64(index) * step
      return TimeWarpSpanRecord(kind: item % 3 == 0 ? .document : .page, source: .front,
                                value: item % 3 == 0 ? "/Users/someone/Projects/app/Sources/File\(item).swift" : "https://example.com/docs/page/\(item)",
                                title: "Title of item \(item)", appBundleId: "com.example.application1", startMs: start, endMs: start + step)
    }
  }

  @Test func activityOverOneSevenAnd31Days() throws {
    insertHistory()
    BenchmarkEncryption.checkpointIfRequested(database.db)
    let timed = TimedDatabase(database)
    let calendar = SummaryTestTime.calendar()
    let end = Self.start + Int64(Self.days) * Self.dayMs
    // The app's own pause between day builds is kept, so cold times are what a caller waits.
    let provider = AppTimeProvider(database: timed, calendar: { calendar }, now: { end + Self.dayMs })
    report("mcp_activity.captures", Double(database.count("SELECT COUNT(*) FROM ts_snapshot;")), "count")

    // Each range starts on days no earlier range touched, so its first call builds every day in it.
    let ranges: [(name: String, firstDay: Int, days: Int)] = [("1d", 0, 1), ("7d", 1, 7), ("31d", 8, 31)]
    for range in ranges {
      let fromMs = Self.start + Int64(range.firstDay) * Self.dayMs
      let toMs = fromMs + Int64(range.days) * Self.dayMs
      let records = placeRecords(fromMs: fromMs, toMs: toMs)
      let handler = MCPActivityHandler(sources: .init(
        report: { provider.report(fromMs: $0, toMs: $1, topK: $2) },
        days: { provider.series(fromMs: $0, toMs: $1, granularity: .day) },
        sessions: { _, _ in [] },
        places: { _, _ in records },
        calendar: { calendar },
        nowMs: { end + Self.dayMs }))
      let request = MCPBridge.ActivityRequest(fromMs: fromMs, toMs: toMs, maxApps: 10, includeSessions: true, includePagesAndFiles: true)

      timed.reset()
      var reply = MCPBridge.ActivityReply()
      report("mcp_activity.cold_\(range.name)", milliseconds { reply = handler.reply(to: request) }, "ms")
      report("mcp_activity.cold_\(range.name)_writes", Double(timed.writes), "count")
      report("mcp_activity.cold_\(range.name)_longest_write", timed.longestWriteMs, "ms")
      report("mcp_activity.cold_\(range.name)_total_write", timed.totalWriteMs, "ms")
      #expect(reply.error == nil)
      #expect(reply.recordedSeconds ?? 0 > 0)
      #expect(reply.daysWithoutRecording?.isEmpty == true)
      #expect(reply.pagesAndFiles?.count == MCPActivityHandler.maxPlaces)

      timed.reset()
      report("mcp_activity.warm_\(range.name)", medianMs(runs: 9) { _ = handler.reply(to: request) }, "ms")
      report("mcp_activity.warm_\(range.name)_writes", Double(timed.writes), "count")
      report("mcp_activity.places_50k_\(range.name)", medianMs(runs: 9) {
        _ = MCPActivityPlaces.top(records, fromMs: fromMs, toMs: toMs, limit: MCPActivityHandler.maxPlaces)
      }, "ms")
      let text = MCPActivityTool.content(for: reply)
      if case let .text(json)? = text.first { report("mcp_activity.reply_\(range.name)_bytes", Double(json.utf8.count), "bytes") }
    }
  }
}
