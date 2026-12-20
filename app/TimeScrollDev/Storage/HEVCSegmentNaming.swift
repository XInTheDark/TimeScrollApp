import Foundation

/// Picks the file stem of the segment each frame is written to. Every opened segment gets a fresh
/// tag, so a restart, a size change or a vault toggle within one minute never reuses a file name
/// that earlier rows point at. Decided on the caller's thread, mirroring the writer queue's
/// rollover and close rules, so a snapshot row gets the path its frame is actually written to.
final class HEVCSegmentNaming: @unchecked Sendable {
  struct Key: Equatable {
    let startMs: Int64
    let encrypt: Bool
    let width: Int
    let height: Int
  }

  private let segmentMs: Int64
  private let base: (Int64) -> String
  private let makeTag: () -> String
  private let lock = NSLock()
  private var open: (key: Key, stem: String)?

  /// - Parameter base: the stem without its tag for a segment start, e.g. "seg-2026-11-15-10-04-00-d1".
  init(segmentMs: Int64,
       base: @escaping (Int64) -> String,
       makeTag: @escaping () -> String = HEVCSegmentNaming.randomTag) {
    self.segmentMs = segmentMs
    self.base = base
    self.makeTag = makeTag
  }

  static func randomTag() -> String {
    String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
  }

  /// The stem for a frame at `timestampMs` going into the segment described by `key`. The segment
  /// is treated as closed after its last-millisecond frame, as the writer closes it then too.
  func stem(for key: Key, timestampMs: Int64) -> String {
    lock.lock()
    defer { lock.unlock() }
    let stem: String
    if let open, open.key == key {
      stem = open.stem
    } else {
      stem = "\(base(key.startMs))-\(makeTag())"
    }
    open = timestampMs >= key.startMs + segmentMs - 1 ? nil : (key, stem)
    return stem
  }

  /// Marks the open segment closed once its minute has passed; returns its stem so the writer
  /// closes that one segment. A frame named later gets a new stem instead of reopening it.
  func closeIfExpired(nowMs: Int64) -> String? {
    lock.lock()
    defer { lock.unlock() }
    guard let open, nowMs >= open.key.startMs + segmentMs - 1 else { return nil }
    self.open = nil
    return open.stem
  }

  /// Marks the open segment closed (shutdown).
  func closeAll() {
    lock.lock()
    open = nil
    lock.unlock()
  }
}
