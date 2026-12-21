import Foundation

/// A record of the storage move in progress, written before the first entry moves and removed
/// when the move ends. One found at launch means the app was killed mid-move, leaving the
/// database and its media in two folders (see `StorageMoveRecovery`).
///
/// It lives beside the shared settings rather than in either folder, since either may be on a
/// volume that is no longer there.
struct StorageMoveJournal {
  struct Record: Codable, Equatable {
    let oldRoot: String
    let newRoot: String
    /// Names of the entries whose transfer began. One of these found in both folders is this
    /// move's own unfinished copy; any other entry found in the new folder was there before.
    var started: [String] = []
  }

  let url: URL

  static var shared: StorageMoveJournal {
    StorageMoveJournal(url: StoragePaths.sharedSupportRoot().appendingPathComponent("storage-move.json"))
  }

  func read() -> Record? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(Record.self, from: data)
  }

  /// Throws when the record cannot be stored: a move with no record could not be recovered.
  func begin(oldRoot: String, newRoot: String) throws {
    try write(Record(oldRoot: oldRoot, newRoot: newRoot))
  }

  func markStarted(_ name: String) {
    guard var record = read(), !record.started.contains(name) else { return }
    record.started.append(name)
    try? write(record)
  }

  func clear() {
    try? FileManager.default.removeItem(at: url)
  }

  /// Atomic, and flushed to the disk before returning: the files it describes move right after.
  private func write(_ record: Record) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(record).write(to: url, options: .atomic)
    let fd = open(url.path, O_RDONLY)
    guard fd >= 0 else { return }
    _ = fcntl(fd, F_FULLFSYNC)
    close(fd)
  }
}
