import XCTest
@testable import TimeScroll

/// The vault's "not encrypted yet" inventory covers posters as well as media, and counts only
/// files that still exist.
final class VaultPlaintextInventoryTests: XCTestCase {
  func test_plaintextThumbsAndRemainingCount() async throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("ts_inventory_\(UUID().uuidString)", isDirectory: true)
    let dir = root.appendingPathComponent("Snapshots/day", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let storageRoot = StorageRootSnapshot()
    defer {
      storageRoot.restore()
      try? fm.removeItem(at: root)
    }
    DB.shared.close()
    await MainActor.run { StoragePaths.setStorageFolder(root) }
    try DB.shared.openIfNeeded()
    XCTAssertEqual(try VaultFileMigration.remainingPlaintextCount(), 0, "empty database")

    func file(_ name: String, create: Bool = true) throws -> String {
      let url = dir.appendingPathComponent(name)
      if create { try Data(name.utf8).write(to: url) }
      return url.path
    }
    let t: Int64 = 1_800_000_000_000
    // Encrypted media with a plaintext poster left by a crash.
    let a = try DB.shared.insertSnapshot(startedAtMs: t, path: try file("seg-a.tse"), text: "", appBundleId: nil, appName: nil, boxes: [],
                                         bytes: nil, width: nil, height: nil, format: nil, hash64: nil, thumbPath: try file("poster-a.heic"))
    // Fully encrypted row.
    _ = try DB.shared.insertSnapshot(startedAtMs: t + 1, path: try file("b.tse"), text: "", appBundleId: nil, appName: nil, boxes: [],
                                     bytes: nil, width: nil, height: nil, format: nil, hash64: nil, thumbPath: try file("poster-b.tse"))
    // Plaintext media, no poster.
    _ = try DB.shared.insertSnapshot(startedAtMs: t + 2, path: try file("c.heic"), text: "", appBundleId: nil, appName: nil, boxes: [],
                                     bytes: nil, width: nil, height: nil, format: nil, hash64: nil, thumbPath: nil)
    // Plaintext row whose files are already gone: nothing left to protect.
    _ = try DB.shared.insertSnapshot(startedAtMs: t + 3, path: try file("d.heic", create: false), text: "", appBundleId: nil, appName: nil, boxes: [],
                                     bytes: nil, width: nil, height: nil, format: nil, hash64: nil, thumbPath: try file("poster-d.heic", create: false))

    let thumbs = try DB.shared.listPlaintextThumbs(limit: 10)
    XCTAssertEqual(thumbs.map(\.path).map { ($0 as NSString).lastPathComponent }, ["poster-a.heic", "poster-d.heic"])
    XCTAssertEqual(thumbs.first?.id, a)
    XCTAssertEqual(try DB.shared.listPlaintextThumbs(limit: 10, afterID: a).count, 1, "paging continues after the given id")
    XCTAssertEqual(try VaultFileMigration.remainingPlaintextCount(), 2, "poster-a and c.heic")
  }
}
