import Accelerate
import Foundation
import Testing
@testable import TimeScroll

struct EmbeddingMatrixTests {
  private func normalizedVector(dim: Int, seed: UInt64) -> [Float] {
    var state = seed == 0 ? 1 : seed
    var vec = [Float](repeating: 0, count: dim)
    var sumSq: Float = 0
    for i in 0..<dim {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      let v = Float(Int64(bitPattern: state) % 10_000) / 10_000.0
      vec[i] = v
      sumSq += v * v
    }
    let inv = 1.0 / sqrt(max(sumSq, 1e-12))
    for i in 0..<dim { vec[i] *= inv }
    return vec
  }

  private func exactDot(_ a: [Float], _ b: [Float]) -> Float {
    var result: Float = 0
    vDSP_dotpr(a, 1, b, 1, &result, vDSP_Length(min(a.count, b.count)))
    return result
  }

  @Test func quantizationMatchesExactCosineWithinToleranceAndSupportsUpsertInPlace() {
    let dim = 512
    let matrix = EmbeddingMatrix(dim: dim)
    matrix.reserveCapacity(16)
    let query = normalizedVector(dim: dim, seed: 42)
    var expected: [(id: Int64, score: Float)] = []

    for i in 1...12 {
      let vec = normalizedVector(dim: dim, seed: UInt64(i * 97 + 3))
      vec.withUnsafeBufferPointer { buf in
        matrix.upsert(snapshotId: Int64(i),
                      startedAtMs: Int64(i) * 1000,
                      appBundleId: i % 2 == 0 ? "com.apple.Safari" : "com.apple.Terminal",
                      captureKind: .screen,
                      audioSourceKind: nil,
                      updatedAtMs: Int64(i) * 1000,
                      vector: buf)
      }
      expected.append((Int64(i), exactDot(query, vec)))
    }

    // Overwrite snapshot 1 with the exact query vector so it must rank #1 with score ~1.0.
    matrix.upsert(EmbeddingMatrixRow(snapshotId: 1, startedAtMs: 1000, appBundleId: "com.apple.Terminal",
                                     captureKind: .screen, audioSourceKind: nil, vector: query, updatedAtMs: 99_000))
    #expect(matrix.rowCount == 12)
    #expect(matrix.stats == EmbeddingStats(count: 12, maxUpdatedAtMs: 99_000))

    let noFilter = EmbeddingMatrixFilter(startMs: nil, endMs: nil, appBundleIds: nil, captureKinds: nil, audioSourceKinds: nil)
    let ranked = matrix.rank(query: query, threshold: -2.0, filter: noFilter)
    #expect(ranked.count == 12)
    #expect(ranked.first?.id == Int64(1))
    #expect(abs((ranked.first?.score ?? 0) - 1.0) < 0.015)

    for (id, exact) in expected where id != 1 {
      let actual = ranked.first { $0.id == id }?.score ?? 99
      #expect(abs(actual - exact) < 0.015)
    }
  }

  @Test func filteredAndCandidateRankingRespectFiltersAndTieBreakByNewerTimestamp() {
    let matrix = EmbeddingMatrix(dim: 4)
    let unit: [Float] = [1, 0, 0, 0]
    let zero: [Float] = [0, 0, 0, 0]

    matrix.upsert(EmbeddingMatrixRow(snapshotId: 1, startedAtMs: 100, appBundleId: "app.a", captureKind: .screen, audioSourceKind: nil, vector: unit, updatedAtMs: 100))
    matrix.upsert(EmbeddingMatrixRow(snapshotId: 2, startedAtMs: 200, appBundleId: "app.a", captureKind: .screen, audioSourceKind: nil, vector: unit, updatedAtMs: 200))
    matrix.upsert(EmbeddingMatrixRow(snapshotId: 3, startedAtMs: 300, appBundleId: "app.b", captureKind: .audio, audioSourceKind: .microphone, vector: unit, updatedAtMs: 300))
    matrix.upsert(EmbeddingMatrixRow(snapshotId: 4, startedAtMs: 400, appBundleId: "app.a", captureKind: .screen, audioSourceKind: nil, vector: zero, updatedAtMs: 400))

    let appFilter = EmbeddingMatrixFilter(startMs: 50, endMs: 250, appBundleIds: ["app.a"], captureKinds: [.screen], audioSourceKinds: nil)
    let filtered = matrix.rank(query: unit, threshold: 0.5, filter: appFilter)
    #expect(filtered.map(\.id) == [Int64(2), Int64(1)])

    let candidateRanked = matrix.rank(query: unit, threshold: 0.5, filter: appFilter, candidateIds: [1, 3, 2, 999])
    #expect(candidateRanked.map(\.id) == [Int64(2), Int64(1)])

    let audioFilter = EmbeddingMatrixFilter(startMs: nil, endMs: nil, appBundleIds: nil, captureKinds: [.audio], audioSourceKinds: [.microphone])
    let audioRanked = matrix.rank(query: unit, threshold: 0.5, filter: audioFilter)
    #expect(audioRanked.map(\.id) == [Int64(3)])
  }
}
