import Foundation

/// Moves TimeScroll's entries from one storage root to another, all or nothing: if any entry
/// fails, the entries already moved go back, so the database and its media never end up split
/// across two folders.
enum StorageTransfer {
  enum Outcome: Equatable {
    /// Every entry is in the new root.
    case moved
    /// An entry failed and everything was put back; the old root is complete.
    case rolledBack
    /// An entry failed and putting the others back failed too; data is in both roots.
    case partial
  }

  /// Moves `source` to `destination` (both absent/present as named). Injected by tests.
  typealias Mover = (_ source: URL, _ destination: URL) throws -> Void

  private struct Step {
    let source: URL
    let destination: URL
    /// Where an entry already at `destination` was renamed to, restored on rollback.
    let setAside: URL?
  }

  /// Moves the old root's data into `newRoot`, preserving names. Only TimeScroll's own entries
  /// move out of a user-picked folder (see `StoragePaths.storageEntries`). Anything already at a
  /// destination name is set aside rather than deleted.
  static func move(from oldRoot: URL, to newRoot: URL, mover: Mover = moveOrCopy) -> Outcome {
    let fm = FileManager.default
    var done: [Step] = []
    for source in StoragePaths.storageEntries(in: oldRoot) {
      let destination = newRoot.appendingPathComponent(source.lastPathComponent)
      guard fm.fileExists(atPath: source.path), normalizedPath(of: source) != normalizedPath(of: destination) else { continue }
      var aside: URL?
      do {
        if fm.fileExists(atPath: destination.path) { aside = try setAside(destination) }
        _ = try? fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try mover(source, destination)
        done.append(Step(source: source, destination: destination, setAside: aside))
      } catch {
        fputs("[StorageMigration] could not move \(source.lastPathComponent): \(error.localizedDescription)\n", stderr)
        let failed = Step(source: source, destination: destination, setAside: aside)
        return rollBack(failed: failed, done: done, mover: mover) ? .rolledBack : .partial
      }
    }
    return .moved
  }

  /// Whether the old root stays the one in use. After a partial move data is in both folders, and
  /// the app stays with the database: switching away from it would start an empty one.
  static func keepsOldRoot(_ outcome: Outcome, oldRoot: URL, newRoot: URL) -> Bool {
    switch outcome {
    case .moved: return false
    case .rolledBack: return true
    case .partial:
      let fm = FileManager.default
      let name = StoragePaths.dbURL().lastPathComponent
      return fm.fileExists(atPath: oldRoot.appendingPathComponent(name).path)
        && !fm.fileExists(atPath: newRoot.appendingPathComponent(name).path)
    }
  }

  /// Undoes a failed move. The failed entry's source is intact (a copy removes its source only
  /// after it completes), so its partial destination is removed; moved entries go back.
  private static func rollBack(failed: Step, done: [Step], mover: Mover) -> Bool {
    let fm = FileManager.default
    var restored = true
    if fm.fileExists(atPath: failed.source.path) {
      if fm.fileExists(atPath: failed.destination.path) {
        restored = (try? fm.removeItem(at: failed.destination)) != nil && restored
      }
      restored = restoreAside(failed) && restored
    } else {
      restored = false
    }
    for step in done.reversed() {
      // A copy whose source removal partly failed leaves both; never merge or delete then.
      guard !fm.fileExists(atPath: step.source.path) else {
        fputs("[StorageMigration] could not restore \(step.source.lastPathComponent): source still present\n", stderr)
        restored = false
        continue
      }
      do {
        try mover(step.destination, step.source)
        restored = restoreAside(step) && restored
      } catch {
        fputs("[StorageMigration] could not restore \(step.source.lastPathComponent): \(error.localizedDescription)\n", stderr)
        restored = false
      }
    }
    return restored
  }

  private static func restoreAside(_ step: Step) -> Bool {
    guard let aside = step.setAside else { return true }
    guard !FileManager.default.fileExists(atPath: step.destination.path) else { return false }
    return (try? FileManager.default.moveItem(at: aside, to: step.destination)) != nil
  }

  /// Renames an existing destination entry so a move never overwrites data already there.
  private static func setAside(_ url: URL) throws -> URL {
    let stamp = Int(Date().timeIntervalSince1970)
    let aside = url.deletingLastPathComponent()
      .appendingPathComponent("\(url.lastPathComponent).replaced-\(stamp)")
    try FileManager.default.moveItem(at: url, to: aside)
    return aside
  }

  /// Renames when possible; across volumes, copies and removes the source only once the copy is complete.
  static func moveOrCopy(_ source: URL, _ destination: URL) throws {
    let fm = FileManager.default
    do {
      try fm.moveItem(at: source, to: destination)
    } catch {
      try copyItem(src: source, dst: destination)
      _ = try? fm.removeItem(at: source)
    }
  }

  private static func copyItem(src: URL, dst: URL) throws {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    if fm.fileExists(atPath: src.path, isDirectory: &isDir), isDir.boolValue {
      try fm.createDirectory(at: dst, withIntermediateDirectories: true)
      let items = try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
      for i in items {
        try copyItem(src: i, dst: dst.appendingPathComponent(i.lastPathComponent))
      }
    } else {
      let parent = dst.deletingLastPathComponent()
      if !fm.fileExists(atPath: parent.path) { try fm.createDirectory(at: parent, withIntermediateDirectories: true) }
      let tmp = dst.appendingPathExtension("tmp")
      if fm.fileExists(atPath: tmp.path) { _ = try? fm.removeItem(at: tmp) }
      try fm.copyItem(at: src, to: tmp)
      let _ = try fm.replaceItemAt(dst, withItemAt: tmp)
    }
  }

  private static func normalizedPath(of url: URL) -> String {
    url.resolvingSymlinksInPath().standardizedFileURL.path
  }
}
