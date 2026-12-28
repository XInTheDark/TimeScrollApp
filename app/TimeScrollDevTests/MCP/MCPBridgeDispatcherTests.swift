import Foundation
import Testing
@testable import TimeScroll

/// The bridge's envelope: a bare message still searches, every kind passes the same gates.
struct MCPBridgeDispatcherTests {
  final class Calls: @unchecked Sendable {
    var searches: [MCPBridge.SearchRequest] = []
    var screens: [MCPBridge.ScreenAtRequest] = []
    var activities: [MCPBridge.ActivityRequest] = []
    var summaries: [MCPBridge.SummariesRequest] = []
  }

  private func dispatcher(_ calls: Calls, enabled: Bool = true, locked: Bool = false) -> MCPBridgeDispatcher {
    MCPBridgeDispatcher(
      isEnabled: { enabled },
      isVaultLocked: { locked },
      search: { calls.searches.append($0); return .init(rows: [], error: nil) },
      screenAt: { calls.screens.append($0); return .init(requestedTime: "r") },
      activity: { calls.activities.append($0); return .init(from: "f", to: "t") },
      summaries: { calls.summaries.append($0); return .init(summaries: []) })
  }

  private let search = MCPBridge.SearchRequest(query: "vault", maxResults: 5, includeImages: false, startMs: nil, endMs: nil,
                                               textOnly: true, apps: nil, imageMaxPixel: nil)
  private let screen = MCPBridge.ScreenAtRequest(timeMs: 42, toleranceSeconds: 300, includeImage: false, imageMaxPixel: nil)
  private let activity = MCPBridge.ActivityRequest(fromMs: 1, toMs: 2, maxApps: 10, includeSessions: true, includePagesAndFiles: true)
  private let summaries = MCPBridge.SummariesRequest(fromMs: 1, toMs: 2, period: .week)

  private func encode<T: Encodable>(_ value: T) throws -> Data { try JSONEncoder().encode(value) }
  private func error(_ data: Data) throws -> MCPBridge.ErrorReply { try JSONDecoder().decode(MCPBridge.ErrorReply.self, from: data) }

  private func messages() throws -> [(kind: String?, data: Data)] {
    [(nil, try encode(search)),
     (MCPBridge.Kind.screenAt, try encode(MCPBridge.Envelope(kind: MCPBridge.Kind.screenAt, payload: screen))),
     (MCPBridge.Kind.activity, try encode(MCPBridge.Envelope(kind: MCPBridge.Kind.activity, payload: activity))),
     (MCPBridge.Kind.summaries, try encode(MCPBridge.Envelope(kind: MCPBridge.Kind.summaries, payload: summaries)))]
  }

  @Test func aMessageWithoutAKindIsASearch() throws {
    let calls = Calls()
    let reply = dispatcher(calls).reply(to: try encode(search))
    #expect(calls.searches.map(\.query) == ["vault"])
    #expect(calls.screens.isEmpty && calls.activities.isEmpty)
    let decoded = try JSONDecoder().decode(MCPBridge.SearchResponse.self, from: reply)
    #expect(decoded.error == nil && decoded.rows?.isEmpty == true)
    // The reply carries no kind, so a helper from before the envelope reads it as it always did.
    #expect(try JSONDecoder().decode(MCPBridge.KindProbe.self, from: reply).kind == nil)
  }

  @Test func eachKindReachesItsHandlerAndIsEchoed() throws {
    let calls = Calls()
    let subject = dispatcher(calls)
    let screenReply = try JSONDecoder().decode(MCPBridge.ScreenAtReply.self, from: subject.reply(to: try messages()[1].data))
    let activityReply = try JSONDecoder().decode(MCPBridge.ActivityReply.self, from: subject.reply(to: try messages()[2].data))
    let summariesReply = try JSONDecoder().decode(MCPBridge.SummariesReply.self, from: subject.reply(to: try messages()[3].data))
    #expect(calls.summaries == [summaries] && summariesReply.kind == MCPBridge.Kind.summaries)
    #expect(calls.screens == [screen] && calls.activities == [activity] && calls.searches.isEmpty)
    #expect(screenReply.kind == MCPBridge.Kind.screenAt && screenReply.requestedTime == "r")
    #expect(activityReply.kind == MCPBridge.Kind.activity && activityReply.from == "f")
  }

  @Test func anUnknownKindIsRefusedWithItsKind() throws {
    let calls = Calls()
    let reply = try error(dispatcher(calls).reply(to: Data(#"{"kind":"delete_everything","payload":{}}"#.utf8)))
    #expect(reply.kind == "delete_everything")
    #expect(reply.error == MCPBridgeDispatcher.unknownKindMessage)
    #expect(calls.searches.isEmpty && calls.screens.isEmpty && calls.activities.isEmpty && calls.summaries.isEmpty)
  }

  @Test func withMCPOffEveryKindIsRefused() throws {
    let calls = Calls()
    for message in try messages() {
      let reply = try error(dispatcher(calls, enabled: false).reply(to: message.data))
      #expect(reply.error == MCPBridgeDispatcher.turnedOffMessage)
      #expect(reply.kind == message.kind)
    }
    #expect(calls.searches.isEmpty && calls.screens.isEmpty && calls.activities.isEmpty && calls.summaries.isEmpty)
  }

  @Test func withTheVaultLockedEveryKindIsRefused() throws {
    let calls = Calls()
    for message in try messages() {
      let reply = try error(dispatcher(calls, locked: true).reply(to: message.data))
      #expect(reply.error == MCPBridgeDispatcher.lockedMessage)
      #expect(reply.kind == message.kind)
    }
    #expect(calls.searches.isEmpty && calls.screens.isEmpty && calls.activities.isEmpty && calls.summaries.isEmpty)
  }

  @Test func aMalformedMessageIsAnErrorNotACrash() throws {
    let calls = Calls()
    #expect(try error(dispatcher(calls).reply(to: Data("not json".utf8))).kind == nil)
    let broken = try error(dispatcher(calls).reply(to: Data(#"{"kind":"screen_at","payload":{"timeMs":"soon"}}"#.utf8)))
    #expect(broken.kind == MCPBridge.Kind.screenAt)
    #expect(calls.screens.isEmpty)
  }

  @Test func aReplyFromAnAppThatPredatesAKindHasNoKind() throws {
    // What an older app answers to an envelope it reads as a broken search.
    let old = try encode(MCPBridge.SearchResponse(rows: nil, error: "The data couldn’t be read because it is missing."))
    let seen = try JSONDecoder().decode(MCPBridge.ScreenAtReply.self, from: old)
    #expect(seen.kind == nil)
  }
}
