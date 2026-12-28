import Foundation
import Testing
@testable import TimeScroll

/// What each tool accepts and what it sends back to the assistant.
struct MCPToolTests {
  private func object(_ content: MCPContent) throws -> [String: Any] {
    guard case let .text(text) = content else { throw MCPToolError("not text") }
    return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
  }

  // MARK: Definitions

  @Test func fourToolsWithDistinctNamesAndDeclaredRequiredArguments() throws {
    let tools: [(name: String, schema: [String: Any])] = [
      (MCPSearchTool.name, MCPSearchTool.inputSchema),
      (MCPScreenAtTool.name, MCPScreenAtTool.inputSchema),
      (MCPActivityTool.name, MCPActivityTool.inputSchema),
      (MCPSummariesTool.name, MCPSummariesTool.inputSchema)
    ]
    #expect(Set(tools.map(\.name)) == ["search_timescroll", "get_screen_at", "get_activity", "get_summaries"])
    for tool in tools {
      #expect(tool.schema["type"] as? String == "object")
      let properties = try #require(tool.schema["properties"] as? [String: Any])
      let required = try #require(tool.schema["required"] as? [String])
      #expect(required.allSatisfy { properties[$0] != nil })
      #expect(JSONSerialization.isValidJSONObject(tool.schema))
    }
  }

  // MARK: JSON

  @Test func jsonKeepsFieldOrderEscapesTextAndDropsNil() {
    let json = MCPJSON.record(["time": .string("a\"b\n"), "missing": nil, "n": .int(-3), "ok": .bool(true),
                               "list": .array([.string("x"), .record(["k": .int(1)])])])
    #expect(json.text == #"{"time":"a\"b\n","n":-3,"ok":true,"list":["x",{"k":1}]}"#)
  }

  // MARK: search_timescroll

  @Test func searchArgumentsGetTheirDefaultsAndLimits() throws {
    let plain = try MCPSearchTool.request(from: [:])
    #expect(plain.query == nil)
    #expect(plain.maxResults == 20)
    #expect(!plain.includeImages && !plain.textOnly)
    #expect(plain.startMs == nil && plain.endMs == nil && plain.apps == nil)

    let full = try MCPSearchTool.request(from: ["query": "vault", "max_results": 500, "include_images": true, "text_only": true,
                                            "apps": [String](), "date_range": ["from": "2026-12-16", "to": "2026-12-16"]])
    #expect(full.maxResults == 100)
    #expect(full.includeImages && full.textOnly)
    #expect(full.apps == nil)
    #expect(full.endMs! - full.startMs! == Int64(86_400_000 - 1))
  }

  /// An unreadable bound used to be dropped, which searched all of time without saying so.
  @Test func aSearchDateThatCannotBeReadIsAnError() throws {
    #expect(throws: MCPToolError.self) { try MCPSearchTool.request(from: ["date_range": ["from": "yesterday"]]) }
    #expect(throws: MCPToolError.self) { try MCPSearchTool.request(from: ["date_range": ["to": 20261216]]) }
    #expect(throws: MCPToolError.self) {
      try MCPSearchTool.request(from: ["date_range": ["from": "2026-12-17", "to": "2026-12-16"]])
    }
    // Either bound alone, or none, is still fine.
    let open = try MCPSearchTool.request(from: ["date_range": ["from": "2026-12-16"]])
    #expect(open.startMs != nil && open.endMs == nil)
    #expect(try MCPSearchTool.request(from: ["date_range": [String: Any]()]).startMs == nil)
  }

  @Test func searchRowsCarryTheLinkAndPlaceInOrder() throws {
    var row = MCPBridge.SearchRow(time: "2026-12-16T15:42:07+08:00", app: "Safari", ocrText: "pricing", imageJPEG: Data([1, 2]))
    row.link = "timescroll://moment?t=1797406927000"
    row.place = MCPBridge.Place(url: "https://example.com/pricing", title: "Pricing")
    let response = MCPBridge.SearchResponse(rows: [row], error: nil,
                                            matches: [MCPBridge.Place(file: "/tmp/a.txt", lastSeen: "2026-12-16T10:00:00+08:00")])

    let withImages = MCPSearchTool.content(for: response, includeImages: true)
    #expect(withImages.count == 3)
    #expect(withImages[0] == .text(#"{"time":"2026-12-16T15:42:07+08:00","link":"timescroll:\/\/moment?t=1797406927000","app":"Safari","url":"https:\/\/example.com\/pricing","ocr_text":"pricing","has_image":true}"#))
    #expect(withImages[1] == .jpeg(Data([1, 2])))
    let matches = try #require(try object(withImages[2])["matching_pages_and_files"] as? [[String: Any]])
    #expect(matches.first?["file"] as? String == "/tmp/a.txt")
    #expect(matches.first?["last_seen"] as? String == "2026-12-16T10:00:00+08:00")

    let withoutImages = MCPSearchTool.content(for: response, includeImages: false)
    #expect(withoutImages.count == 2)
    #expect(try object(withoutImages[0])["has_image"] as? Bool == false)
  }

  @Test func aRowFromAnOlderAppHasNoLink() throws {
    let row = MCPBridge.SearchRow(time: "t", app: "a", ocrText: "o", imageJPEG: nil)
    let content = MCPSearchTool.content(for: .init(rows: [row], error: nil), includeImages: false)
    #expect(try object(content[0])["link"] == nil)
  }

  // MARK: get_screen_at

  @Test func screenAtNeedsATimeAndClampsTolerance() throws {
    #expect(throws: MCPToolError.self) { try MCPScreenAtTool.request(from: [:]) }
    #expect(throws: MCPToolError.self) { try MCPScreenAtTool.request(from: ["time": "3:40 pm"]) }
    #expect(throws: MCPToolError.self) { try MCPScreenAtTool.request(from: ["time": "2026-12-16"]) }

    let plain = try MCPScreenAtTool.request(from: ["time": "2026-12-16T07:40:00Z"])
    #expect(plain == .init(timeMs: 1_797_406_800_000, toleranceSeconds: 300, includeImage: false, imageMaxPixel: nil))
    #expect(try MCPScreenAtTool.request(from: ["time": "2026-12-16T07:40:00Z", "tolerance_seconds": 0]).toleranceSeconds == 0)
    #expect(try MCPScreenAtTool.request(from: ["time": "2026-12-16T07:40:00Z", "tolerance_seconds": 99_999]).toleranceSeconds == 3600)
    #expect(try MCPScreenAtTool.request(from: ["time": "2026-12-16T07:40:00Z", "tolerance_seconds": -5]).toleranceSeconds == 0)
  }

  @Test func aFoundScreenIsOneRowThenItsImage() throws {
    var reply = MCPBridge.ScreenAtReply(requestedTime: "2026-12-16T15:40:00+08:00")
    reply.screen = .init(time: "2026-12-16T15:38:00+08:00", link: "timescroll://moment?t=1", secondsFromRequest: 120,
                         screenUnchanged: false, app: "Xcode", place: MCPBridge.Place(file: "/a.swift"), ocrText: "func", imageJPEG: Data([9]))
    let content = MCPScreenAtTool.content(for: reply)
    #expect(content.count == 2)
    #expect(content[0] == .text(#"{"time":"2026-12-16T15:38:00+08:00","link":"timescroll:\/\/moment?t=1","requested_time":"2026-12-16T15:40:00+08:00","seconds_from_request":120,"app":"Xcode","file":"\/a.swift","ocr_text":"func","has_image":true}"#))
    #expect(content[1] == .jpeg(Data([9])))
  }

  @Test func anUnchangedScreenSaysSo() throws {
    var reply = MCPBridge.ScreenAtReply(requestedTime: "r")
    reply.screen = .init(time: "t", link: "l", secondsFromRequest: 1_200, screenUnchanged: true, app: "Preview", ocrText: "")
    let row = try object(MCPScreenAtTool.content(for: reply)[0])
    #expect(row["screen_unchanged"] as? Bool == true)
    #expect(row["has_image"] as? Bool == false)
  }

  @Test func nothingFoundIsAnAnswerNotAnError() throws {
    var reply = MCPBridge.ScreenAtReply(requestedTime: "2026-12-16T03:00:00+08:00")
    reply.nearestBefore = "2026-12-15T23:10:00+08:00"
    let content = MCPScreenAtTool.content(for: reply)
    #expect(content == [.text(#"{"requested_time":"2026-12-16T03:00:00+08:00","found":false,"nearest_before":"2026-12-15T23:10:00+08:00"}"#)])
  }

  // MARK: get_activity

  @Test func activityNeedsAnOrderedRangeOfAtMost31Days() throws {
    #expect(throws: MCPToolError.self) { try MCPActivityTool.request(from: ["to": "2026-12-16"]) }
    #expect(throws: MCPToolError.self) { try MCPActivityTool.request(from: ["from": "soon", "to": "2026-12-16"]) }
    #expect(throws: MCPToolError.self) { try MCPActivityTool.request(from: ["from": "2026-12-16T10:00:00Z", "to": "2026-12-16T10:00:00Z"]) }
    #expect(throws: MCPToolError.self) { try MCPActivityTool.request(from: ["from": "2026-12-17", "to": "2026-12-16"]) }
    #expect(throws: MCPToolError.self) { try MCPActivityTool.request(from: ["from": "2026-11-01", "to": "2026-12-16"]) }
    _ = try MCPActivityTool.request(from: ["from": "2026-12-01", "to": "2026-12-31"])   // 31 whole days
  }

  @Test func aPlainDateRangeCoversWholeDays() throws {
    let oneDay = try MCPActivityTool.request(from: ["from": "2026-12-16", "to": "2026-12-16"])
    let length = oneDay.toMs - oneDay.fromMs
    #expect(length >= Int64(23 * 3_600_000) && length <= Int64(25 * 3_600_000))
    #expect(oneDay.maxApps == 10 && oneDay.includeSessions && oneDay.includePagesAndFiles)

    let exact = try MCPActivityTool.request(from: ["from": "2026-12-16T05:00:00Z", "to": "2026-12-16T10:00:00Z", "max_apps": 99,
                                                   "include_sessions": false, "include_pages_and_files": false])
    #expect(exact.toMs - exact.fromMs == Int64(5 * 3_600_000))
    #expect(exact.maxApps == 25 && !exact.includeSessions && !exact.includePagesAndFiles)
  }

  @Test func activityListsAreLeftOutWhenNotProvidedAndFlaggedWhenCut() throws {
    var reply = MCPBridge.ActivityReply(from: "f", to: "t")
    reply.recordedSeconds = 0
    reply.apps = []
    reply.otherSeconds = 0
    reply.daysWithoutRecording = ["2026-12-14"]
    let empty = try object(MCPActivityTool.content(for: reply)[0])
    #expect(empty["recorded_seconds"] as? Int == 0)
    #expect(empty["sessions"] == nil && empty["pages_and_files"] == nil)
    #expect(empty["sessions_truncated"] == nil && empty["pages_and_files_truncated"] == nil)
    #expect(empty["days_without_recording"] as? [String] == ["2026-12-14"])

    reply.apps = [.init(app: "Xcode", bundleId: "com.apple.dt.Xcode", seconds: 7_810), .init(app: "Unknown", bundleId: nil, seconds: 5)]
    reply.sessions = [.init(start: "s", end: "e", link: "timescroll://moment?t=2", apps: ["Xcode"], keywords: ["vault"])]
    reply.sessionsTruncated = true
    reply.pagesAndFiles = [.init(place: MCPBridge.Place(url: "https://example.com", title: "Docs", lastSeen: "ls"), seconds: 60)]
    reply.pagesAndFilesTruncated = true
    let full = try object(MCPActivityTool.content(for: reply)[0])
    let apps = try #require(full["apps"] as? [[String: Any]])
    #expect(apps[0]["bundle_id"] as? String == "com.apple.dt.Xcode")
    #expect(apps[1]["bundle_id"] == nil)
    #expect((full["sessions"] as? [[String: Any]])?.first?["link"] as? String == "timescroll://moment?t=2")
    #expect(full["sessions_truncated"] as? Bool == true)
    let place = try #require((full["pages_and_files"] as? [[String: Any]])?.first)
    #expect(place["url"] as? String == "https://example.com")
    #expect(place["title"] as? String == "Docs")
    #expect(place["seconds"] as? Int == 60)
    #expect(full["pages_and_files_truncated"] as? Bool == true)
  }
}
