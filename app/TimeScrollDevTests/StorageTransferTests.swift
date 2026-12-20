import Foundation
import Testing
@testable import TimeScroll

/// A storage move is all or nothing: one failed entry puts every moved entry back.
@Suite(.serialized)
struct StorageTransferTests {
  private let fm = FileManager.default

  private func roots() throws -> (old: URL, new: URL) {
    let tmp = fm.temporaryDirectory
    let old = tmp.appendingPathComponent("st_old_\(UUID().uuidString)", isDirectory: true)
    let new = tmp.appendingPathComponent("st_new_\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: old, withIntermediateDirectories: true)
    try fm.createDirectory(at: new, withIntermediateDirectories: true)
    // Owned entries of a user-picked folder: database, snapshots, videos.
    try Data("db".utf8).write(to: old.appendingPathComponent("db.sqlite"))
    for (dir, file) in [("Snapshots/day", "a.heic"), ("Videos", "seg-1.mov")] {
      let d = old.appendingPathComponent(dir, isDirectory: true)
      try fm.createDirectory(at: d, withIntermediateDirectories: true)
      try Data(file.utf8).write(to: d.appendingPathComponent(file))
    }
    return (old, new)
  }

  private func cleanup(_ r: (old: URL, new: URL)) {
    try? fm.removeItem(at: r.old)
    try? fm.removeItem(at: r.new)
  }

  private func contents(_ root: URL) -> Set<String> {
    let e = fm.enumerator(atPath: root.path)
    var out = Set<String>()
    while let p = e?.nextObject() as? String { out.insert(p) }
    return out
  }

  @Test func allEntriesMove() throws {
    let r = try roots()
    defer { cleanup(r) }
    let before = contents(r.old)
    #expect(StorageTransfer.move(from: r.old, to: r.new) == .moved)
    #expect(contents(r.new) == before)
    #expect(contents(r.old).isEmpty)
  }

  @Test func failedEntryPutsEverythingBack() throws {
    let r = try roots()
    defer { cleanup(r) }
    let before = contents(r.old)
    let mover: StorageTransfer.Mover = { source, destination in
      if source.lastPathComponent == "Videos" {
        // A cross-volume copy that dies halfway leaves a partial destination behind.
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        throw NSError(domain: "test", code: 1)
      }
      try StorageTransfer.moveOrCopy(source, destination)
    }
    #expect(StorageTransfer.move(from: r.old, to: r.new, mover: mover) == .rolledBack)
    #expect(contents(r.old) == before)
    #expect(contents(r.new).isEmpty)
  }

  @Test func rollbackRestoresEntriesThatWereSetAside() throws {
    let r = try roots()
    defer { cleanup(r) }
    let existing = r.new.appendingPathComponent("db.sqlite")
    try Data("other".utf8).write(to: existing)
    let mover: StorageTransfer.Mover = { source, destination in
      if source.lastPathComponent == "Videos" { throw NSError(domain: "test", code: 1) }
      try StorageTransfer.moveOrCopy(source, destination)
    }
    #expect(StorageTransfer.move(from: r.old, to: r.new, mover: mover) == .rolledBack)
    #expect(try Data(contentsOf: existing) == Data("other".utf8))
    #expect(try Data(contentsOf: r.old.appendingPathComponent("db.sqlite")) == Data("db".utf8))
    #expect(contents(r.new) == ["db.sqlite"])
  }

  @Test func failedRestoreReportsPartial() throws {
    let r = try roots()
    defer { cleanup(r) }
    var moves = 0
    let mover: StorageTransfer.Mover = { source, destination in
      moves += 1
      // First entry moves, second fails, and moving the first back fails too.
      if moves == 1 { try StorageTransfer.moveOrCopy(source, destination); return }
      throw NSError(domain: "test", code: 1)
    }
    #expect(StorageTransfer.move(from: r.old, to: r.new, mover: mover) == .partial)
  }

  @Test func aPartialMoveStaysWithTheDatabase() throws {
    let r = try roots()
    defer { cleanup(r) }
    // The database went back, an entry after it could not: the old folder still holds the database.
    try Data("stranded".utf8).write(to: r.new.appendingPathComponent("Videos"))
    #expect(StorageTransfer.keepsOldRoot(.partial, oldRoot: r.old, newRoot: r.new))
    // The database moved and could not go back: the new folder is the one to use.
    try fm.moveItem(at: r.old.appendingPathComponent("db.sqlite"), to: r.new.appendingPathComponent("db.sqlite"))
    #expect(!StorageTransfer.keepsOldRoot(.partial, oldRoot: r.old, newRoot: r.new))
    #expect(StorageTransfer.keepsOldRoot(.rolledBack, oldRoot: r.old, newRoot: r.new))
    #expect(!StorageTransfer.keepsOldRoot(.moved, oldRoot: r.old, newRoot: r.new))
  }

  @Test func emptyRootMovesNothing() throws {
    let tmp = fm.temporaryDirectory
    let old = tmp.appendingPathComponent("st_empty_\(UUID().uuidString)", isDirectory: true)
    let new = tmp.appendingPathComponent("st_empty_new_\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: old, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: old); try? fm.removeItem(at: new) }
    #expect(StorageTransfer.move(from: old, to: new) == .moved)
  }
}
