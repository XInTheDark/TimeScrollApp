import Foundation

/// Time Warp changes made while the database couldn't be written (a locked vault), kept on disk
/// encrypted to the vault's public key, like captures taken while locked. Append-only: each batch
/// is a length followed by its envelope, so a half-written one only loses itself.
final class TimeWarpSpool {
  /// About two weeks locked. Beyond this, further context is dropped.
  static let maxBytes = 16 * 1024 * 1024

  private let location: () -> URL
  private let seal: (Data) throws -> Data
  private let unseal: (Data) throws -> Data
  private let isAwaitingKey: () -> Bool

  init(location: @escaping () -> URL = TimeWarpSpool.defaultLocation,
       seal: @escaping (Data) throws -> Data = { try FileCrypter.shared.encryptData($0, timestampMs: 0) },
       unseal: @escaping (Data) throws -> Data = { try FileCrypter.shared.decryptData($0) },
       isAwaitingKey: @escaping () -> Bool = TimeWarpSpool.vaultKeyIsNotInstalled) {
    self.location = location
    self.seal = seal
    self.unseal = unseal
    self.isAwaitingKey = isAwaitingKey
  }

  /// True while the vault is on and its key isn't in memory. An unlock opens the database a moment
  /// before it installs the key, so a writable database doesn't mean this can be read yet.
  static func vaultKeyIsNotInstalled() -> Bool {
    StoragePaths.sharedBool(forKey: "settings.vaultEnabled") && VaultKeys.shared.databaseKey == nil
  }

  /// The key to read this with is still to come, so reading must wait and nothing may be removed.
  var awaitsKey: Bool { isAwaitingKey() }

  /// Beside the queued captures, so it moves with the storage folder and goes with a data reset.
  static func defaultLocation() -> URL {
    StoragePaths.ingestQueueDir().appendingPathComponent("timewarp.twq")
  }

  var hasContent: Bool {
    StoragePaths.withSecurityScope { FileManager.default.fileExists(atPath: location().path) }
  }

  func append(_ writes: [TimeWarpWrite]) {
    guard !writes.isEmpty, let json = try? JSONEncoder().encode(writes), let blob = try? seal(json) else { return }
    StoragePaths.withSecurityScope {
      let url = location()
      try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
      guard let handle = try? FileHandle(forWritingTo: url), let size = try? handle.seekToEnd() else { return }
      defer { try? handle.close() }
      guard Int(size) + blob.count <= Self.maxBytes else { return }
      var length = UInt32(blob.count).bigEndian
      var record = withUnsafeBytes(of: &length) { Data($0) }
      record.append(blob)
      try? handle.write(contentsOf: record)
    }
  }

  /// Every kept change, oldest first. Nil when the file can't be decrypted yet, so it stays.
  func read() -> [TimeWarpWrite]? {
    let data = StoragePaths.withSecurityScope { try? Data(contentsOf: location()) }
    guard let data else { return [] }
    var writes: [TimeWarpWrite] = []
    var offset = data.startIndex
    while data.endIndex - offset >= 4 {
      let length = data[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
      guard length > 0, data.endIndex - offset - 4 >= length else { break }
      let blob = data.subdata(in: offset + 4..<offset + 4 + length)
      offset += 4 + length
      guard let json = try? unseal(blob) else { return nil }
      writes += (try? JSONDecoder().decode([TimeWarpWrite].self, from: json)) ?? []
    }
    return writes
  }

  func remove() {
    StoragePaths.withSecurityScope { _ = try? FileManager.default.removeItem(at: location()) }
  }
}
