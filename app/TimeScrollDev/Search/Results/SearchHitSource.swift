import Foundation

/// The screens a search matches, handed out in the order they should be read: for "best match",
/// the exact phrase first, then all the words.
struct SearchHitSource {
  struct Hit: Sendable {
    let meta: SnapshotMeta
    let tier: Int
  }
  /// `query` is nil for the latest screens.
  typealias Fetch = @Sendable (_ query: String?, _ limit: Int, _ offset: Int) -> [SnapshotMeta]

  /// Most results by meaning put in date order; past this they are too loosely related to matter.
  static let meaningByDateLimit = 500

  private struct Phase {
    let query: String?
    let tier: Int
  }

  /// A query costs about the same however many screens it returns, and asking again goes through
  /// every match once more, so it is asked for more than is needed at once. Reading the matching
  /// line of a screen used to cost enough that the first read was kept small; it no longer does.
  static let readAhead = 1_024

  private var phases: [Phase]
  private let fetch: Fetch
  private let datesMeaning: Bool
  private let oldestFirst: Bool
  private var byDate: [SnapshotMeta]?
  private var offset = 0
  private var buffer: ArraySlice<SnapshotMeta> = []
  /// Whether `buffer` holds the last screens of the current phase.
  private var isLastPage = false
  private var seen = Set<Int64>()

  init(criteria: SearchCriteria, fetch: @escaping Fetch) {
    self.fetch = fetch
    let text = criteria.trimmed
    datesMeaning = criteria.ranksByMeaning && criteria.sort != .best
    oldestFirst = criteria.sort == .oldest
    if text.isEmpty {
      phases = [Phase(query: nil, tier: 2)]
    } else if criteria.ranksByMeaning {
      phases = [Phase(query: text, tier: 3)]
    } else if criteria.sort == .best, !text.contains("\""), text.contains(where: \.isWhitespace) {
      phases = [Phase(query: "\"\(text)\"", tier: 1), Phase(query: text, tier: 2)]
    } else {
      phases = [Phase(query: text, tier: 2)]
    }
  }

  var isDone: Bool { phases.isEmpty }

  /// Up to `limit` screens not handed out before; empty once there are no more.
  mutating func next(_ limit: Int) -> [Hit] {
    var hits: [Hit] = []
    while hits.count < limit, let phase = phases.first {
      if buffer.isEmpty { read(phase, wanting: limit - hits.count) }
      let taken = buffer.prefix(limit - hits.count)
      buffer = buffer.dropFirst(taken.count)
      hits += taken.filter { seen.insert($0.id).inserted }.map { Hit(meta: $0, tier: phase.tier) }
      if buffer.isEmpty, isLastPage { endPhase() }
    }
    return hits
  }

  private mutating func read(_ phase: Phase, wanting: Int) {
    let size = max(wanting, Self.readAhead)
    let page = page(of: phase.query, limit: size)
    offset += page.count
    isLastPage = page.count < size
    buffer = page[...]
  }

  private mutating func endPhase() {
    phases.removeFirst()
    offset = 0
    isLastPage = false
  }

  private mutating func page(of query: String?, limit: Int) -> [SnapshotMeta] {
    guard datesMeaning else { return fetch(query, limit, offset) }
    let all = byDate ?? fetch(query, Self.meaningByDateLimit, 0).sorted {
      oldestFirst ? $0.startedAtMs < $1.startedAtMs : $0.startedAtMs > $1.startedAtMs
    }
    byDate = all
    return Array(all.dropFirst(offset).prefix(limit))
  }
}
