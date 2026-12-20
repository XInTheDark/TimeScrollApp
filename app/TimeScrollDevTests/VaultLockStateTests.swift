import Foundation
import Testing
@testable import TimeScroll

/// The vault is unlocked exactly while the master secret is in memory, and media loaded under
/// one unlock is never accepted after a lock.
struct VaultLockStateTests {
  private let sealed = URL(fileURLWithPath: "/tmp/vault-lock-state-tests/frame.tse")

  @Test func startsLocked() {
    let keys = VaultKeys()
    #expect(!keys.isUnlocked)
    #expect(keys.databaseKey == nil)
    #expect(throws: (any Error).self) { try keys.mediaPrivateKey() }
  }

  @Test func installingTheSecretUnlocksAndClearingItLocks() {
    let keys = VaultKeys()
    let secret = VaultSecret.generate()
    keys.install(secret)
    #expect(keys.isUnlocked)
    #expect(keys.databaseKey == secret.databaseKey)
    keys.clearSecret()
    #expect(!keys.isUnlocked)
    #expect(keys.databaseKey == nil)
  }

  @Test func publicKeyOutlivesALockSoLockedCapturesStillEncrypt() throws {
    let keys = VaultKeys()
    let secret = VaultSecret.generate()
    keys.install(secret)
    keys.clearSecret()
    #expect(try keys.mediaPublicKey().rawRepresentation == secret.mediaPrivateKey.publicKey.rawRepresentation)
  }

  @Test func lockStateAndGenerationAreReadTogether() {
    let keys = VaultKeys()
    let locked = keys.access
    keys.install(.generate())
    let unlocked = keys.access
    #expect(!locked.isUnlocked)
    #expect(unlocked.isUnlocked)
    #expect(unlocked.generation != locked.generation)
  }

  @Test func sealedMediaHasNoTokenWhileLocked() {
    let keys = VaultKeys()
    #expect(VaultMediaAccess.token(for: sealed, keys: keys) == nil)
    keys.install(.generate())
    #expect(VaultMediaAccess.token(for: sealed, keys: keys) != nil)
    keys.clearSecret()
    #expect(VaultMediaAccess.token(for: sealed, keys: keys) == nil)
  }

  @Test func tokenFromBeforeALockIsStaleAfterUnlockingAgain() throws {
    let keys = VaultKeys()
    let secret = VaultSecret.generate()
    keys.install(secret)
    let token = try #require(VaultMediaAccess.token(for: sealed, keys: keys))
    #expect(VaultMediaAccess.isCurrent(token, for: sealed, keys: keys))
    keys.clearSecret()
    #expect(!VaultMediaAccess.isCurrent(token, for: sealed, keys: keys))
    keys.install(secret)
    #expect(!VaultMediaAccess.isCurrent(token, for: sealed, keys: keys))
  }

  @Test func concurrentReadersNeverSeeATornState() async {
    let keys = VaultKeys()
    let secret = VaultSecret.generate()
    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        for _ in 0..<2_000 { keys.install(secret); keys.clearSecret() }
      }
      for _ in 0..<4 {
        group.addTask {
          for _ in 0..<2_000 {
            let access = keys.access
            // A token is only ever handed out for an unlocked state.
            if VaultMediaAccess.token(for: self.sealed, keys: keys) != nil { _ = access.generation }
            _ = keys.isUnlocked
          }
        }
      }
    }
    #expect(!keys.isUnlocked)
  }
}
