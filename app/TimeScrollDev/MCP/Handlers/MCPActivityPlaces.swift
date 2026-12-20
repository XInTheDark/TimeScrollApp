import Foundation

/// Totals the time each page, file or window was in front during a range, from Time Warp's records.
enum MCPActivityPlaces {
    struct Total: Equatable {
        let kind: TimeWarpItemKind
        let value: String
        let title: String?
        let ms: Int64
        let lastSeenMs: Int64
    }

    /// The `limit` items in front longest, longest first, and whether any were left out. Only the
    /// part of a record inside `[fromMs, toMs)` counts. Apps and Warp points are not places.
    static func top(_ records: [TimeWarpSpanRecord], fromMs: Int64, toMs: Int64, limit: Int) -> (totals: [Total], truncated: Bool) {
        struct Key: Hashable {
            let kind: TimeWarpItemKind
            let value: String
        }
        struct Sum {
            var ms: Int64 = 0
            var lastSeenMs: Int64 = .min
            var title: String?
            var titleSeenMs: Int64 = .min
        }
        var sums: [Key: Sum] = [:]
        for record in records where record.source == .front && record.kind != .app && record.kind != .warpPoint {
            let start = max(record.startMs, fromMs)
            let end = min(record.endMs, toMs)
            guard end > start else { continue }
            var sum = sums[Key(kind: record.kind, value: record.value)] ?? Sum()
            sum.ms += end - start
            sum.lastSeenMs = max(sum.lastSeenMs, end)
            if let title = record.title, record.startMs >= sum.titleSeenMs {
                sum.title = title
                sum.titleSeenMs = record.startMs
            }
            sums[Key(kind: record.kind, value: record.value)] = sum
        }
        let sorted = sums.sorted { lhs, rhs in
            lhs.value.ms != rhs.value.ms ? lhs.value.ms > rhs.value.ms : lhs.key.value < rhs.key.value
        }
        let totals = sorted.prefix(max(0, limit)).map {
            Total(kind: $0.key.kind, value: $0.key.value, title: $0.value.title, ms: $0.value.ms, lastSeenMs: $0.value.lastSeenMs)
        }
        return (totals, sorted.count > totals.count)
    }
}
