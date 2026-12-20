import Foundation
import Testing
@testable import TimeScroll

struct EmbeddingANNIndexCatchUpTests {
  private let identity = VectorSearchIdentity(provider: "p", model: "m", dim: 2, dbPath: "/db")

  /// Two clusters, along x and along y, holding snapshots 1...3 saved as of time 100.
  private func saved(count: Int = 3, maxUpdatedAtMs: Int64 = 100) -> EmbeddingANNIndex {
    func entry(_ id: Int64) -> EmbeddingANNPostingEntry {
      EmbeddingANNPostingEntry(snapshotId: id, startedAtMs: id * 1_000, appBundleId: "com.a")
    }
    return EmbeddingANNIndex(
      metadata: EmbeddingANNIndexMetadata(version: EmbeddingANNIndexMetadata.currentVersion, provider: "p", model: "m",
                                          dim: 2, dbPath: "/db", embeddingCount: count, maxUpdatedAtMs: maxUpdatedAtMs,
                                          clusterCount: 2, builtAtMs: 0),
      clusters: [EmbeddingANNCluster(centroid: [1, 0], items: [entry(3), entry(1)]),
                 EmbeddingANNCluster(centroid: [0, 1], items: [entry(2)])])
  }

  private func added(_ id: Int64, _ vector: [Float]) -> EmbeddingIndexEntry {
    EmbeddingIndexEntry(snapshotId: id, startedAtMs: id * 1_000, appBundleId: "com.a", vector: vector)
  }

  private func ids(_ index: EmbeddingANNIndex?) -> [[Int64]] {
    index?.clusters.map { $0.items.map(\.snapshotId) } ?? []
  }

  @Test func newEmbeddingsJoinTheirNearestClusterNewestFirst() {
    var asked: (Int64, Int64, Int)?
    let result = EmbeddingANNIndexCatchUp.apply(to: saved(), identity: identity,
                                                stats: EmbeddingStats(count: 5, maxUpdatedAtMs: 300)) { after, through, limit in
      asked = (after, through, limit)
      return [added(5, [0.1, 0.9]), added(4, [0.9, 0.1])]
    }
    #expect(asked?.0 == 100)
    #expect(asked?.1 == 300)
    #expect(ids(result) == [[4, 3, 1], [5, 2]])
    #expect(result?.metadata.matches(identity: identity, stats: EmbeddingStats(count: 5, maxUpdatedAtMs: 300)) == true)
  }

  @Test func aSnapshotEmbeddedAgainMovesAndIsCountedOnce() {
    let result = EmbeddingANNIndexCatchUp.apply(to: saved(), identity: identity,
                                                stats: EmbeddingStats(count: 3, maxUpdatedAtMs: 300)) { _, _, _ in
      [added(1, [0, 1])]
    }
    #expect(ids(result) == [[3], [2, 1]])
    #expect(result?.metadata.embeddingCount == 3)
  }

  @Test func aDeletionSinceTheSaveNeedsARebuild() {
    // One added and one deleted: the counts can't be reconciled from additions alone.
    let stats = EmbeddingStats(count: 3, maxUpdatedAtMs: 300)
    #expect(EmbeddingANNIndexCatchUp.apply(to: saved(), identity: identity, stats: stats) { _, _, _ in [added(4, [1, 0])] } == nil)
    // Fewer than were saved.
    #expect(EmbeddingANNIndexCatchUp.apply(to: saved(), identity: identity,
                                           stats: EmbeddingStats(count: 2, maxUpdatedAtMs: 300)) { _, _, _ in [] } == nil)
  }

  @Test func nothingToCatchUpWithOrTooMuchNeedsARebuild() {
    let never: EmbeddingANNIndexCatchUp.Added = { _, _, _ in Issue.record("should not read"); return [] }
    // Not behind in time: whatever differs isn't something added later.
    #expect(EmbeddingANNIndexCatchUp.apply(to: saved(), identity: identity,
                                           stats: EmbeddingStats(count: 4, maxUpdatedAtMs: 100), added: never) == nil)
    #expect(EmbeddingANNIndexCatchUp.apply(to: saved(), identity: identity,
                                           stats: EmbeddingStats(count: 3 + EmbeddingANNIndexCatchUp.maxAdded + 1, maxUpdatedAtMs: 300),
                                           added: never) == nil)
    let other = VectorSearchIdentity(provider: "p", model: "other", dim: 2, dbPath: "/db")
    #expect(EmbeddingANNIndexCatchUp.apply(to: saved(), identity: other,
                                           stats: EmbeddingStats(count: 4, maxUpdatedAtMs: 300), added: never) == nil)
    // Many re-embedded: the count is close, but more came back than may be applied.
    let many = (0...Int64(EmbeddingANNIndexCatchUp.maxAdded)).map { added($0 + 10, [1, 0]) }
    #expect(EmbeddingANNIndexCatchUp.apply(to: saved(), identity: identity,
                                           stats: EmbeddingStats(count: 4, maxUpdatedAtMs: 300)) { _, _, _ in many } == nil)
  }

  @Test func theQueryReturnsOnlyThisModelsEmbeddingsWrittenInTheWindow() throws {
    let database = try SummaryTestDatabase()
    DB.createEmbeddingIndexesIfNeeded(db: database.db)
    for (time, vector) in [(10, [1, 0]), (20, [0, 1]), (30, [1, 1]), (40, [2, 2])] as [(Int64, [Float])] {
      database.addScreen(at: time, textId: time, vector: vector)
    }
    database.addScreen(at: 50, textId: 50, vector: [1, 0], model: "other")
    database.addEmbedding(snapshotId: 999, vector: [1, 0]) // no snapshot
    database.exec("UPDATE ts_embedding SET updated_at_ms = snapshot_id * 100;")

    func entries(after: Int64, through: Int64, limit: Int = 10) -> [EmbeddingIndexEntry] {
      DB.embeddingIndexEntries(requireDim: 2, requireProvider: "p", requireModel: "m",
                               updatedAfterMs: after, throughMs: through, limit: limit, db: database.db)
    }
    let found = entries(after: 100, through: 300).sorted { $0.snapshotId < $1.snapshotId }
    #expect(found.map(\.snapshotId) == [2, 3])
    #expect(found.map(\.vector) == [[0, 1], [1, 1]])
    #expect(found.map(\.startedAtMs) == [20, 30])
    #expect(entries(after: 0, through: 100_000).count == 4)
    #expect(entries(after: 0, through: 100_000, limit: 2).count == 2)
    #expect(entries(after: 400, through: 100_000).isEmpty)
  }
}
