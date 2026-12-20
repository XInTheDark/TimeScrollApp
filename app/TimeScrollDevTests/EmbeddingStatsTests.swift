import Foundation
import SQLCipher
import Testing
@testable import TimeScroll

struct EmbeddingStatsTests {
  private func stats(_ database: SummaryTestDatabase, dim: Int = 2, provider: String = "p", model: String = "m") -> EmbeddingStats {
    DB.embeddingStats(requireDim: dim, requireProvider: provider, requireModel: model, db: database.db)
  }

  private func indexNames(_ database: SummaryTestDatabase) -> Set<String> {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    sqlite3_prepare_v2(database.db, "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'ts_embedding';", -1, &stmt, nil)
    var names: Set<String> = []
    while sqlite3_step(stmt) == SQLITE_ROW { names.insert(String(cString: sqlite3_column_text(stmt, 0))) }
    return names
  }

  @Test func anEmptyTableGivesZero() throws {
    let database = try SummaryTestDatabase()
    DB.createEmbeddingIndexesIfNeeded(db: database.db)
    #expect(stats(database) == EmbeddingStats(count: 0, maxUpdatedAtMs: 0))
  }

  @Test func onlyTheIdentitysVectorsWithASnapshotCount() throws {
    let database = try SummaryTestDatabase()
    DB.createEmbeddingIndexesIfNeeded(db: database.db)
    database.addScreen(at: 10, textId: 1, vector: [1, 0])
    database.addScreen(at: 20, textId: 2, vector: [0, 1])
    database.addScreen(at: 30, textId: 3, vector: [1, 0], model: "other")
    database.addScreen(at: 40, textId: 4, vector: [1, 0, 0])
    database.addEmbedding(snapshotId: 999, vector: [1, 0])
    database.exec("UPDATE ts_embedding SET updated_at_ms = snapshot_id * 100;")
    database.exec("UPDATE ts_embedding SET updated_at_ms = 50000 WHERE snapshot_id = 999 OR model = 'other' OR dim = 3;")

    #expect(stats(database) == EmbeddingStats(count: 2, maxUpdatedAtMs: 200))
    #expect(stats(database, model: "other") == EmbeddingStats(count: 1, maxUpdatedAtMs: 50000))
    #expect(stats(database, dim: 3) == EmbeddingStats(count: 1, maxUpdatedAtMs: 50000))
    #expect(stats(database, provider: "q") == EmbeddingStats(count: 0, maxUpdatedAtMs: 0))
  }

  @Test func deletingASnapshotLowersTheStats() throws {
    let database = try SummaryTestDatabase()
    DB.createEmbeddingIndexesIfNeeded(db: database.db)
    database.addScreen(at: 10, textId: 1, vector: [1, 0])
    database.addScreen(at: 20, textId: 2, vector: [0, 1])
    database.exec("UPDATE ts_embedding SET updated_at_ms = snapshot_id * 100;")
    database.exec("DELETE FROM ts_snapshot WHERE id = 2;")
    #expect(stats(database) == EmbeddingStats(count: 1, maxUpdatedAtMs: 100))
  }

  /// The check runs before every AI search; reading the table would read every stored vector.
  @Test func theCheckReadsOnlyAnIndex() throws {
    let database = try SummaryTestDatabase()
    DB.createEmbeddingIndexesIfNeeded(db: database.db)
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = """
    EXPLAIN QUERY PLAN SELECT COUNT(*), COALESCE(MAX(e.updated_at_ms), 0) FROM ts_embedding e
    JOIN ts_snapshot s ON s.id = e.snapshot_id WHERE e.dim = ? AND e.provider = ? AND e.model = ?;
    """
    #expect(sqlite3_prepare_v2(database.db, sql, -1, &stmt, nil) == SQLITE_OK)
    var steps: [String] = []
    while sqlite3_step(stmt) == SQLITE_ROW { steps.append(String(cString: sqlite3_column_text(stmt, 3))) }
    #expect(steps.contains { $0.hasPrefix("SEARCH e USING COVERING INDEX idx_ts_embedding_stats") })
  }

  @Test func oldIndexesAreReplacedAndTheMigrationCanRunAgain() throws {
    let database = try SummaryTestDatabase()
    database.exec("CREATE INDEX idx_ts_embedding_dim ON ts_embedding(dim); CREATE INDEX idx_ts_embedding_model ON ts_embedding(model);")
    database.addScreen(at: 10, textId: 1, vector: [1, 0])
    DB.createEmbeddingIndexesIfNeeded(db: database.db)
    DB.createEmbeddingIndexesIfNeeded(db: database.db)
    let names = indexNames(database)
    #expect(names.isSuperset(of: ["idx_ts_embedding_identity", "idx_ts_embedding_provider_model", "idx_ts_embedding_stats"]))
    #expect(names.isDisjoint(with: ["idx_ts_embedding_dim", "idx_ts_embedding_model"]))
    #expect(stats(database).count == 1)
  }
}
