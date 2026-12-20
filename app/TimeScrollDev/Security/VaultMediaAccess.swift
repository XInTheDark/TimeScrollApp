import Foundation

enum VaultMediaAccess {
  /// Posted in this process, on the thread that locked or unlocked the vault, after the lock
  /// state changed. Observers drop decrypted media before the poster continues.
  static let didChange = Notification.Name("com.muzhen.TimeScroll.vaultMediaAccessChanged")
  struct Token: Hashable {
    let generation: UInt64
    let vaultEnabled: Bool
  }

  static func token(for url: URL, keys: VaultKeys = .shared) -> Token? {
    let access = keys.access
    let enabled = (StoragePaths.sharedObject(forKey: "settings.vaultEnabled") as? Bool)
      ?? UserDefaults.standard.bool(forKey: "settings.vaultEnabled")
    if enabled || url.pathExtension.lowercased() == "tse" {
      guard access.isUnlocked else { return nil }
    }
    return Token(generation: access.generation, vaultEnabled: enabled)
  }

  static func isCurrent(_ token: Token, for url: URL, keys: VaultKeys = .shared) -> Bool {
    self.token(for: url, keys: keys) == token
  }
}
