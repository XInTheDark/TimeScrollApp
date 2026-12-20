import Foundation

/// Brings a saved index up to date with the embeddings written since, instead of clustering the
/// whole corpus again. The saved file is behind after every quit or vault lock, because captures
/// keep adding embeddings while no index is in memory to receive them.
enum EmbeddingANNIndexCatchUp {
  /// Beyond this many additions the clusters no longer fit the corpus; build afresh.
  static let maxAdded = 20_000

  /// Embeddings updated after the first time, up to and including the second; at most `limit`.
  typealias Added = (_ afterMs: Int64, _ throughMs: Int64, _ limit: Int) -> [EmbeddingIndexEntry]

  /// The index as of `stats`, or nil when only a rebuild gets there: it belongs to another model
  /// or database, too much was added, or snapshots were deleted (their entries can't be found here).
  static func apply(to index: EmbeddingANNIndex, identity: VectorSearchIdentity, stats: EmbeddingStats,
                    added: Added) -> EmbeddingANNIndex? {
    let saved = index.metadata
    guard saved.version == EmbeddingANNIndexMetadata.currentVersion, saved.provider == identity.provider,
          saved.model == identity.model, saved.dim == identity.dim, saved.dbPath == identity.dbPath,
          !index.clusters.isEmpty, saved.maxUpdatedAtMs < stats.maxUpdatedAtMs,
          stats.count >= saved.embeddingCount, stats.count - saved.embeddingCount <= maxAdded else { return nil }
    let entries = added(saved.maxUpdatedAtMs, stats.maxUpdatedAtMs, maxAdded + 1)
    guard entries.count <= maxAdded else { return nil }

    var index = index
    // A snapshot embedded again is moved, not counted twice.
    let changed = Set(entries.map(\.snapshotId))
    var removed = 0
    for cluster in index.clusters.indices {
      let before = index.clusters[cluster].items.count
      index.clusters[cluster].items.removeAll { changed.contains($0.snapshotId) }
      removed += before - index.clusters[cluster].items.count
    }
    var touched = Set<Int>()
    for entry in entries {
      let cluster = nearestCluster(to: entry.vector, in: index)
      index.clusters[cluster].items.append(EmbeddingANNPostingEntry(snapshotId: entry.snapshotId,
                                                                    startedAtMs: entry.startedAtMs,
                                                                    appBundleId: entry.appBundleId))
      touched.insert(cluster)
    }
    for cluster in touched {
      index.clusters[cluster].items.sort {
        $0.startedAtMs == $1.startedAtMs ? $0.snapshotId > $1.snapshotId : $0.startedAtMs > $1.startedAtMs
      }
    }
    // Anything else changed too (a deletion, an older embedding that was never indexed).
    guard saved.embeddingCount - removed + entries.count == stats.count else { return nil }
    index.metadata.embeddingCount = stats.count
    index.metadata.maxUpdatedAtMs = stats.maxUpdatedAtMs
    index.metadata.builtAtMs = Int64(Date().timeIntervalSince1970 * 1000)
    return index
  }

  static func nearestCluster(to vector: [Float], in index: EmbeddingANNIndex) -> Int {
    var best = 0
    var bestScore = -Float.infinity
    for cluster in index.clusters.indices {
      let score = EmbeddingService.dot(vector, index.clusters[cluster].centroid)
      if score > bestScore {
        bestScore = score
        best = cluster
      }
    }
    return best
  }
}
