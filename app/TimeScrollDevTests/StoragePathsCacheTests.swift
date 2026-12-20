import Foundation
import Testing
@testable import TimeScroll

struct StoragePathsCacheTests {
  @Test func cachesReadsAndDetectsExternalWritesAndRemovals() throws {
    let key = "test.storagePathsCache.\(UUID().uuidString)"
    defer { StoragePaths.removeSharedObject(forKey: key) }

    #expect(StoragePaths.sharedString(forKey: key) == nil)
    StoragePaths.setShared("alpha", forKey: key)
    #expect(StoragePaths.sharedString(forKey: key) == "alpha")
    #expect(StoragePaths.sharedString(forKey: key) == "alpha")

    // Simulate another process atomically replacing shared-settings.plist on disk.
    let plistURL = StoragePaths.sharedSupportRoot()
      .appendingPathComponent(StoragePaths.sharedSubdirectoryName, isDirectory: true)
      .appendingPathComponent(StoragePaths.sharedStateFilename)
    let raw = try Data(contentsOf: plistURL)
    var dict = try #require(PropertyListSerialization.propertyList(from: raw, options: [], format: nil) as? [String: Any])
    dict[key] = "beta-external"
    let updated = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
    let tmp = plistURL.appendingPathExtension("external-tmp")
    try updated.write(to: tmp, options: .atomic)
    _ = try FileManager.default.replaceItemAt(plistURL, withItemAt: tmp)

    #expect(StoragePaths.sharedString(forKey: key) == "beta-external")

    // Removing the key clears it cleanly.
    StoragePaths.removeSharedObject(forKey: key)
    #expect(StoragePaths.sharedString(forKey: key) == nil)
  }
}
