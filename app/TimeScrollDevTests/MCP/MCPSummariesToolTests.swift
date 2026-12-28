import Foundation
import Testing
@testable import TimeScroll

struct MCPSummariesToolTests {
  private func object(_ reply: MCPBridge.SummariesReply) throws -> [String: Any] {
    let content = MCPSummariesTool.content(for: reply)
    guard content.count == 1, case let .text(text) = content[0] else { throw MCPToolError("not one text") }
    return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
  }

  @Test func theRangeIsRequiredOrderedAndAtMostAYear() throws {
    #expect(throws: MCPToolError.self) { try MCPSummariesTool.request(from: [:]) }
    #expect(throws: MCPToolError.self) { try MCPSummariesTool.request(from: ["from": "2026-12-16"]) }
    #expect(throws: MCPToolError.self) { try MCPSummariesTool.request(from: ["from": "last week", "to": "2026-12-16"]) }
    #expect(throws: MCPToolError.self) { try MCPSummariesTool.request(from: ["from": "2026-12-17", "to": "2026-12-16"]) }
    #expect(throws: MCPToolError.self) { try MCPSummariesTool.request(from: ["from": "2025-01-01", "to": "2026-12-16"]) }
    _ = try MCPSummariesTool.request(from: ["from": "2028-01-01", "to": "2028-12-31"])   // a leap year
  }

  @Test func thePeriodIsOptionalButMustBeKnown() throws {
    let range: [String: Any] = ["from": "2026-12-16", "to": "2026-12-16"]
    #expect(try MCPSummariesTool.request(from: range).period == nil)
    #expect(try MCPSummariesTool.request(from: range.merging(["period": NSNull()]) { $1 }).period == nil)
    #expect(try MCPSummariesTool.request(from: range.merging(["period": "week"]) { $1 }).period == .week)
    #expect(throws: MCPToolError.self) { try MCPSummariesTool.request(from: range.merging(["period": "hour"]) { $1 }) }
    #expect(throws: MCPToolError.self) { try MCPSummariesTool.request(from: range.merging(["period": 7]) { $1 }) }
  }

  @Test func noSummariesIsAnEmptyList() throws {
    let result = try object(.init(summaries: []))
    #expect((result["summaries"] as? [Any])?.isEmpty == true)
    #expect(result["summaries_truncated"] == nil)
  }

  @Test func aSummaryCarriesItsPeriodLinkAndText() throws {
    let current = MCPBridge.SummariesReply.Summary(period: .day, from: "f", to: "t", link: "timescroll://moment?t=1", text: "Fixed \"vault\"\n\nMore",
                                                   model: "m", createdAt: "c", isOutdated: false)
    let old = MCPBridge.SummariesReply.Summary(period: nil, from: "f", to: "t", link: "l", text: "x", model: "m", createdAt: "c", isOutdated: true)
    let result = try object(.init(summaries: [current, old], truncated: true))
    let rows = try #require(result["summaries"] as? [[String: Any]])
    #expect(rows[0]["period"] as? String == "day" && rows[0]["link"] as? String == "timescroll://moment?t=1")
    #expect(rows[0]["summary"] as? String == "Fixed \"vault\"\n\nMore")
    #expect(rows[0]["model"] as? String == "m" && rows[0]["created"] as? String == "c" && rows[0]["outdated"] == nil)
    #expect(rows[1]["period"] == nil && rows[1]["outdated"] as? Bool == true)
    #expect(result["summaries_truncated"] as? Bool == true)
  }
}
