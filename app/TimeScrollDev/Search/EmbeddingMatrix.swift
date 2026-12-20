import Accelerate
import Foundation

/// One embedding row as loaded from the database.
struct EmbeddingMatrixRow {
    let snapshotId: Int64
    let startedAtMs: Int64
    let appBundleId: String?
    let captureKind: CaptureKind
    let audioSourceKind: AudioSourceKind?
    let vector: [Float]
    let updatedAtMs: Int64
}

/// Filters applied while scoring.
struct EmbeddingMatrixFilter {
    let startMs: Int64?
    let endMs: Int64?
    let appBundleIds: Set<String>?
    let captureKinds: Set<CaptureKind>?
    let audioSourceKinds: Set<AudioSourceKind>?
}

/// All vectors of one embedding identity in a contiguous Int8 matrix (per-row scale), scored
/// block-wise with Accelerate. Vectors are L2-normalized, so symmetric Int8 quantization changes
/// cosine scores by well under 1% while using a quarter of the Float32 memory.
final class EmbeddingMatrix {
    let dim: Int
    private(set) var stats: EmbeddingStats
    private var ids: [Int64] = []
    private var startedAtMs: [Int64] = []
    private var appBundleIds: [String?] = []
    private var captureKinds: [CaptureKind] = []
    private var audioSourceKinds: [AudioSourceKind?] = []
    private var scales: [Float] = []
    private var values: [Int8] = []
    private var rowById: [Int64: Int] = [:]

    // Reusable scratch buffers (safe because EmbeddingMatrixStore serializes access under its lock).
    private var quantizeScratch: [Float]
    private var scanFloats: [Float] = []
    private var scanScores: [Float] = []

    private static let blockRows = 2048

    init(dim: Int) {
        self.dim = dim
        self.stats = EmbeddingStats(count: 0, maxUpdatedAtMs: 0)
        self.quantizeScratch = [Float](repeating: 0, count: max(0, dim))
    }

    var rowCount: Int { ids.count }

    func reserveCapacity(_ count: Int) {
        guard count > 0 else { return }
        ids.reserveCapacity(count)
        startedAtMs.reserveCapacity(count)
        appBundleIds.reserveCapacity(count)
        captureKinds.reserveCapacity(count)
        audioSourceKinds.reserveCapacity(count)
        scales.reserveCapacity(count)
        values.reserveCapacity(count * dim)
        rowById.reserveCapacity(count)
    }

    func upsert(_ row: EmbeddingMatrixRow) {
        row.vector.withUnsafeBufferPointer { buffer in
            upsert(snapshotId: row.snapshotId,
                   startedAtMs: row.startedAtMs,
                   appBundleId: row.appBundleId,
                   captureKind: row.captureKind,
                   audioSourceKind: row.audioSourceKind,
                   updatedAtMs: row.updatedAtMs,
                   vector: buffer)
        }
    }

    /// Quantizes `vector` directly from a caller-owned buffer (e.g. a SQLite blob pointer) into
    /// the contiguous Int8 matrix with zero per-row temporary array allocations.
    func upsert(snapshotId: Int64,
                startedAtMs rowStartedAtMs: Int64,
                appBundleId: String?,
                captureKind: CaptureKind,
                audioSourceKind: AudioSourceKind?,
                updatedAtMs: Int64,
                vector: UnsafeBufferPointer<Float>) {
        guard vector.count >= dim, let src = vector.baseAddress, dim > 0 else { return }
        let index: Int
        if let existing = rowById[snapshotId] {
            index = existing
            startedAtMs[index] = rowStartedAtMs
            appBundleIds[index] = appBundleId
            captureKinds[index] = captureKind
            audioSourceKinds[index] = audioSourceKind
        } else {
            index = ids.count
            rowById[snapshotId] = index
            ids.append(snapshotId)
            startedAtMs.append(rowStartedAtMs)
            appBundleIds.append(appBundleId)
            captureKinds.append(captureKind)
            audioSourceKinds.append(audioSourceKind)
            scales.append(0)
            values.append(contentsOf: repeatElement(Int8(0), count: dim))
        }
        let scale = quantize(src: src, intoRow: index)
        scales[index] = scale
        stats = EmbeddingStats(count: ids.count, maxUpdatedAtMs: max(stats.maxUpdatedAtMs, updatedAtMs))
    }

    /// Scores rows (all, or only `candidateIds`) and returns matches at or above `threshold`,
    /// best first; ties go to the newer snapshot.
    func rank(query: [Float], threshold: Float, filter: EmbeddingMatrixFilter, candidateIds: [Int64]? = nil) -> [(id: Int64, score: Float)] {
        guard query.count >= dim, dim > 0, !ids.isEmpty else { return [] }
        let hasFilter = filter.startMs != nil
            || filter.endMs != nil
            || filter.appBundleIds != nil
            || filter.captureKinds != nil
            || filter.audioSourceKinds != nil
        var scored: [(id: Int64, score: Float, startedAtMs: Int64)] = []
        if let candidateIds {
            for id in candidateIds {
                guard let row = rowById[id], (!hasFilter || passes(row: row, filter: filter)) else { continue }
                let score = scoreSingleRow(row: row, query: query)
                if score >= threshold { scored.append((ids[row], score, startedAtMs[row])) }
            }
        } else if hasFilter {
            for row in 0..<ids.count where passes(row: row, filter: filter) {
                let score = scoreSingleRow(row: row, query: query)
                if score >= threshold { scored.append((ids[row], score, startedAtMs[row])) }
            }
        } else {
            scanAllUnfiltered(query: query, threshold: threshold, scored: &scored)
        }
        scored.sort { $0.score == $1.score ? $0.startedAtMs > $1.startedAtMs : $0.score > $1.score }
        return scored.map { ($0.id, $0.score) }
    }

    private func passes(row: Int, filter: EmbeddingMatrixFilter) -> Bool {
        if let startMs = filter.startMs, startedAtMs[row] < startMs { return false }
        if let endMs = filter.endMs, startedAtMs[row] > endMs { return false }
        if let apps = filter.appBundleIds {
            guard let app = appBundleIds[row], apps.contains(app) else { return false }
        }
        if let kinds = filter.captureKinds, !kinds.contains(captureKinds[row]) { return false }
        if let sources = filter.audioSourceKinds {
            guard let source = audioSourceKinds[row], sources.contains(source) else { return false }
        }
        return true
    }

    private func ensureScanScratch(rows: Int) {
        let neededFloats = rows * dim
        if scanFloats.count < neededFloats {
            scanFloats = [Float](repeating: 0, count: neededFloats)
        }
        if scanScores.count < rows {
            scanScores = [Float](repeating: 0, count: rows)
        }
    }

    private func scanAllUnfiltered(query: [Float], threshold: Float, scored: inout [(id: Int64, score: Float, startedAtMs: Int64)]) {
        let blockRows = min(Self.blockRows, ids.count)
        ensureScanScratch(rows: blockRows)
        var start = 0
        while start < ids.count {
            let rows = min(blockRows, ids.count - start)
            let n = rows * dim
            values.withUnsafeBufferPointer { src in
                scanFloats.withUnsafeMutableBufferPointer { dst in
                    vDSP_vflt8(src.baseAddress! + start * dim, 1, dst.baseAddress!, 1, vDSP_Length(n))
                }
            }
            // (rows x dim) * (dim x 1) -> rows
            vDSP_mmul(scanFloats, 1, query, 1, &scanScores, 1, vDSP_Length(rows), 1, vDSP_Length(dim))
            for offset in 0..<rows {
                let row = start + offset
                let score = scanScores[offset] * scales[row]
                if score >= threshold {
                    scored.append((ids[row], score, startedAtMs[row]))
                }
            }
            start += rows
        }
    }

    private func scoreSingleRow(row: Int, query: [Float]) -> Float {
        values.withUnsafeBufferPointer { src in
            quantizeScratch.withUnsafeMutableBufferPointer { dst in
                vDSP_vflt8(src.baseAddress! + row * dim, 1, dst.baseAddress!, 1, vDSP_Length(dim))
            }
        }
        var dot: Float = 0
        vDSP_dotpr(quantizeScratch, 1, query, 1, &dot, vDSP_Length(dim))
        return dot * scales[row]
    }

    private func quantize(src: UnsafePointer<Float>, intoRow index: Int) -> Float {
        let length = vDSP_Length(dim)
        var maxAbs: Float = 0
        vDSP_maxmgv(src, 1, &maxAbs, length)
        let rowOffset = index * dim
        guard maxAbs > 0 else {
            values.withUnsafeMutableBufferPointer { dst in
                _ = memset(dst.baseAddress! + rowOffset, 0, dim)
            }
            return 0
        }
        let scale = maxAbs / 127
        var invScale: Float = 127 / maxAbs
        var low: Float = -127
        var high: Float = 127
        quantizeScratch.withUnsafeMutableBufferPointer { scratch in
            let buf = scratch.baseAddress!
            vDSP_vsmul(src, 1, &invScale, buf, 1, length)
            vDSP_vclip(buf, 1, &low, &high, buf, 1, length)
            values.withUnsafeMutableBufferPointer { dst in
                vDSP_vfixr8(buf, 1, dst.baseAddress! + rowOffset, 1, length)
            }
        }
        return scale
    }
}
