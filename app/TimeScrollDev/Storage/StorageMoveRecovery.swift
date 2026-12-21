import Foundation

/// Whether a storage move was cut short by the app being killed. While one is, the data is in
/// two folders: nothing may open or create a database, and nothing may record, until the move is
/// finished or the user chooses to stay where they are. Opening the old folder as if nothing had
/// happened would start an empty database beside the half that was left behind.
enum StorageMoveRecovery {
  enum Assessment: Equatable {
    /// No move was in progress, or none of it happened: nothing to recover.
    case clear
    case interrupted(StorageMoveJournal.Record)
  }

  private static let lock = NSLock()
  private static var checked = false
  private static var record: StorageMoveJournal.Record?

  /// The move waiting to be finished. The journal is read the first time anything asks, so the
  /// answer is in place before the first database open, whatever order launch runs in.
  static var interruptedMove: StorageMoveJournal.Record? {
    lock.lock()
    defer { lock.unlock() }
    if !checked {
      checked = true
      let journal = StorageMoveJournal.shared
      switch assess(journal.read()) {
      case .clear:
        journal.clear()
      case .interrupted(let found):
        record = found
      }
    }
    return record
  }

  static var isBlocking: Bool { interruptedMove != nil }

  /// The move was finished or given up: storage is usable again.
  static func resolve() {
    lock.lock()
    record = nil
    checked = true
    lock.unlock()
  }

  /// A journal whose move never got as far as moving anything is not an interrupted move. One
  /// whose new folder cannot be seen (its volume is not connected) still is: the data may be there.
  static func assess(_ record: StorageMoveJournal.Record?,
                     fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Assessment {
    guard let record, !record.started.isEmpty else { return .clear }
    let newRoot = URL(fileURLWithPath: record.newRoot)
    guard fileExists(newRoot.path) else { return .interrupted(record) }
    let arrived = record.started.contains { fileExists(newRoot.appendingPathComponent($0).path) }
    return arrived ? .interrupted(record) : .clear
  }

  static let databaseError = NSError(domain: "TS.DB", code: -103, userInfo: [
    NSLocalizedDescriptionKey: "A move of your data to another folder has not finished",
  ])
}
