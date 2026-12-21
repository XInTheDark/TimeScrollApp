import Foundation
import Testing
@testable import TimeScroll

/// A storage move the app did not survive leaves the data in two folders. It is found at launch
/// from its journal and finished from where it stopped, without deleting what might be the only copy.
@Suite(.serialized)
struct StorageMoveRecoveryTests {
  private let fm = FileManager.default

  /// A user-picked folder holding a database, snapshots and two videos, and an empty new one.
  private func roots() throws -> (old: URL, new: URL) {
    let tmp = fm.temporaryDirectory
    let old = tmp.appendingPathComponent("smr_old_\(UUID().uuidString)", isDirectory: true)
    let new = tmp.appendingPathComponent("smr_new_\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: old, withIntermediateDirectories: true)
    try fm.createDirectory(at: new, withIntermediateDirectories: true)
    try write("db", to: old.appendingPathComponent("db.sqlite"))
    try write("a", to: old.appendingPathComponent("Snapshots/day/a.heic"))
    try write("one", to: old.appendingPathComponent("Videos/seg-1.mov"))
    try write("second", to: old.appendingPathComponent("Videos/seg-2.mov"))
    return (old, new)
  }

  private func write(_ text: String, to url: URL) throws {
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  private func cleanup(_ r: (old: URL, new: URL)) {
    _ = chmod(r.new.path, 0o755)
    try? fm.removeItem(at: r.old)
    try? fm.removeItem(at: r.new)
  }

  private func files(_ root: URL) -> [String: String] {
    var out: [String: String] = [:]
    let e = fm.enumerator(atPath: root.path)
    while let p = e?.nextObject() as? String {
      let url = root.appendingPathComponent(p)
      var isDir: ObjCBool = false
      if fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
        out[p] = String(data: (try? Data(contentsOf: url)) ?? Data(), encoding: .utf8)
      }
    }
    return out
  }

  private static let everything = ["db.sqlite": "db", "Snapshots/day/a.heic": "a",
                                   "Videos/seg-1.mov": "one", "Videos/seg-2.mov": "second"]

  // MARK: Finishing the transfer

  @Test func entriesNotYetMovedAreMovedAndThoseThatArrivedAreLeftAlone() throws {
    let r = try roots()
    defer { cleanup(r) }
    // The database moved (a rename) before the process died; the rest had not started.
    try fm.moveItem(at: r.old.appendingPathComponent("db.sqlite"), to: r.new.appendingPathComponent("db.sqlite"))
    var started: [String] = []
    #expect(StorageTransfer.resume(from: r.old, to: r.new, started: ["db.sqlite"], onStart: { started.append($0) }))
    #expect(files(r.new) == Self.everything)
    #expect(files(r.old).isEmpty)
    #expect(started == ["Snapshots", "Videos"])
  }

  /// Died while copying to another volume: the new folder has part of the entry, the old all of it.
  @Test func aCopyThatStoppedPartWayIsCompleted() throws {
    let r = try roots()
    defer { cleanup(r) }
    try write("one", to: r.new.appendingPathComponent("Videos/seg-1.mov"))
    try write("sec", to: r.new.appendingPathComponent("Videos/seg-2.mov.tmp"))
    #expect(StorageTransfer.resume(from: r.old, to: r.new, started: ["Videos"]))
    #expect(files(r.new) == Self.everything)
    #expect(files(r.old).isEmpty)
  }

  /// Died while removing the copied source: the new folder has all of it, the old only a remainder.
  /// Deleting the new copy and moving the remainder would lose what was already removed.
  @Test func aSourceThatWasHalfRemovedDoesNotCostTheCompleteCopy() throws {
    let r = try roots()
    defer { cleanup(r) }
    try write("one", to: r.new.appendingPathComponent("Videos/seg-1.mov"))
    try write("second", to: r.new.appendingPathComponent("Videos/seg-2.mov"))
    try fm.removeItem(at: r.old.appendingPathComponent("Videos/seg-1.mov"))
    #expect(StorageTransfer.resume(from: r.old, to: r.new, started: ["Videos"]))
    #expect(files(r.new) == Self.everything)
    #expect(files(r.old).isEmpty)
  }

  /// An entry in both folders whose transfer never began was in the new folder before the move.
  @Test func anEntryThatWasAlreadyInTheNewFolderIsSetAsideNotMerged() throws {
    let r = try roots()
    defer { cleanup(r) }
    try write("theirs", to: r.new.appendingPathComponent("Videos/other.mov"))
    #expect(StorageTransfer.resume(from: r.old, to: r.new, started: []))
    let new = files(r.new)
    #expect(new["Videos/seg-1.mov"] == "one" && new["Videos/other.mov"] == nil)
    #expect(new.contains { $0.key.hasPrefix("Videos.replaced-") && $0.key.hasSuffix("/other.mov") && $0.value == "theirs" })
    #expect(files(r.old).isEmpty)
  }

  /// A file there under the same name that is not the copy being made: nothing is overwritten.
  @Test func aFileThatIsNotThisMovesCopyStopsTheResumeAndKeepsBoth() throws {
    let r = try roots()
    defer { cleanup(r) }
    try write("something else entirely", to: r.new.appendingPathComponent("Videos/seg-1.mov"))
    #expect(!StorageTransfer.resume(from: r.old, to: r.new, started: ["Videos"]))
    #expect(files(r.new)["Videos/seg-1.mov"] == "something else entirely")
    #expect(files(r.old)["Videos/seg-1.mov"] == "one")
    #expect(files(r.old)["Videos/seg-2.mov"] == "second")
  }

  /// A resume that fails puts nothing back and deletes nothing; it can be run again.
  @Test func aFailedResumeCanBeRunAgain() throws {
    let r = try roots()
    defer { cleanup(r) }
    try fm.moveItem(at: r.old.appendingPathComponent("db.sqlite"), to: r.new.appendingPathComponent("db.sqlite"))
    let failing: StorageTransfer.Mover = { source, destination in
      if source.lastPathComponent == "Videos" { throw NSError(domain: "test", code: 1) }
      try StorageTransfer.moveOrCopy(source, destination)
    }
    #expect(!StorageTransfer.resume(from: r.old, to: r.new, started: ["db.sqlite"], mover: failing))
    #expect(files(r.old) == ["Videos/seg-1.mov": "one", "Videos/seg-2.mov": "second"])
    #expect(files(r.new)["db.sqlite"] == "db")

    #expect(StorageTransfer.resume(from: r.old, to: r.new, started: ["db.sqlite", "Snapshots", "Videos"]))
    #expect(files(r.new) == Self.everything)
  }

  // MARK: The ordinary move

  @Test func eachEntryIsReportedAsItsTransferBegins() throws {
    let r = try roots()
    defer { cleanup(r) }
    var started: [String] = []
    #expect(StorageTransfer.move(from: r.old, to: r.new, onStart: { started.append($0) }) == .moved)
    #expect(started == ["db.sqlite", "Snapshots", "Videos"])
  }

  /// What was in the new folder before the move is not this move's to remove when setting it
  /// aside is the step that fails.
  @Test func anEntryAlreadyInTheNewFolderSurvivesAFailureToSetItAside() throws {
    let r = try roots()
    defer { cleanup(r) }
    try write("theirs", to: r.new.appendingPathComponent("db.sqlite"))
    // Nothing in the new folder can be renamed, so setting the existing database aside fails.
    #expect(chmod(r.new.path, 0o555) == 0)
    #expect(StorageTransfer.move(from: r.old, to: r.new) == .rolledBack)
    #expect(chmod(r.new.path, 0o755) == 0)
    #expect(files(r.new) == ["db.sqlite": "theirs"])
    #expect(files(r.old) == Self.everything)
  }

  // MARK: The journal and what it means at launch

  @Test func theJournalRecordsTheMoveAndWhatBegan() throws {
    let url = fm.temporaryDirectory.appendingPathComponent("smr-journal-\(UUID().uuidString)/storage-move.json")
    defer { try? fm.removeItem(at: url.deletingLastPathComponent()) }
    let journal = StorageMoveJournal(url: url)
    #expect(journal.read() == nil)
    // Nothing to mark without a move in progress.
    journal.markStarted("Videos")
    #expect(journal.read() == nil)

    try journal.begin(oldRoot: "/a", newRoot: "/b")
    journal.markStarted("db.sqlite")
    journal.markStarted("Videos")
    journal.markStarted("Videos")
    #expect(journal.read() == .init(oldRoot: "/a", newRoot: "/b", started: ["db.sqlite", "Videos"]))
    journal.clear()
    #expect(journal.read() == nil)
  }

  @Test func onlyAMoveThatActuallyMovedSomethingBlocksStorage() {
    let record = StorageMoveJournal.Record(oldRoot: "/old", newRoot: "/new", started: ["db.sqlite", "Videos"])
    #expect(StorageMoveRecovery.assess(nil) == .clear)
    #expect(StorageMoveRecovery.assess(.init(oldRoot: "/old", newRoot: "/new")) == .clear)
    // The new folder is there and nothing of the move is in it: it died before the first transfer.
    #expect(StorageMoveRecovery.assess(record, fileExists: { $0 == "/new" }) == .clear)
    #expect(StorageMoveRecovery.assess(record, fileExists: { ["/new", "/new/Videos"].contains($0) }) == .interrupted(record))
    // Its drive is not connected: the data may be there, so storage stays blocked.
    #expect(StorageMoveRecovery.assess(record, fileExists: { _ in false }) == .interrupted(record))
  }
}
