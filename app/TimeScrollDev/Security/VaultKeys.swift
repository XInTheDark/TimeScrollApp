import CryptoKit
import Foundation

/// In-memory key material for the running app. The media public key is always available once
/// a vault exists (captures encrypt while locked); the master secret is held only while unlocked.
///
/// This is also the only record of whether the vault is unlocked: it is unlocked exactly while
/// the secret is held. Nothing persists that answer, so a crash or restart always starts locked.
final class VaultKeys: @unchecked Sendable {
    static let shared = VaultKeys()
    init() {}

    /// Lock state together with the generation it belongs to, read under one lock.
    struct Access: Equatable {
        let isUnlocked: Bool
        /// Changes on every unlock and lock, so work started before a lock can tell it is stale
        /// even when the vault has been unlocked again since.
        let generation: UInt64
    }

    // Guards the fields below. Never held across keychain or file I/O: capture reads
    // `isUnlocked` for every frame.
    private let lock = NSLock()
    private var secret: VaultSecret?
    private var publicKey: Curve25519.KeyAgreement.PublicKey?
    private var generation: UInt64 = 0

    /// Unlocks: from here every reader sees the vault as unlocked.
    func install(_ secret: VaultSecret) {
        lock.lock(); defer { lock.unlock() }
        self.secret = secret
        publicKey = secret.mediaPrivateKey.publicKey
        generation &+= 1
    }

    /// Forgets the secret (vault lock). The public key stays cached.
    func clearSecret() {
        lock.lock(); defer { lock.unlock() }
        secret = nil
        generation &+= 1
    }

    /// True while the master secret is in memory. Safe from any thread.
    var isUnlocked: Bool {
        lock.lock(); defer { lock.unlock() }
        return secret != nil
    }

    var access: Access {
        lock.lock(); defer { lock.unlock() }
        return Access(isUnlocked: secret != nil, generation: generation)
    }

    /// Re-reads (and re-checks) the public key on next use (the storage folder, and its manifest, moved).
    func reloadPublicKey() {
        lock.lock(); defer { lock.unlock() }
        publicKey = secret?.mediaPrivateKey.publicKey
    }

    var databaseKey: Data? {
        lock.lock(); defer { lock.unlock() }
        return secret?.databaseKey
    }

    func mediaPublicKey() throws -> Curve25519.KeyAgreement.PublicKey {
        lock.lock()
        let cached = publicKey
        lock.unlock()
        if let cached { return cached }
        // Keychain and manifest reads happen outside the lock. Two first callers may both load;
        // they read the same pinned key, so either result is the one to keep.
        let raw = try VaultRecipientCheck.recipient(trusted: try Self.trustedPublicKey(),
                                                    manifestKey: VaultManifest.load()?.mediaPublicKey)
        let key = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw)
        lock.lock(); defer { lock.unlock() }
        if let publicKey { return publicKey }
        publicKey = key
        return key
    }

    /// The keychain-pinned public key. Vaults from before pinning derive it once from the
    /// keychain secret, which is equally outside the storage folder, and pin it.
    private static func trustedPublicKey() throws -> Data? {
        if let pinned = try VaultPublicKeyPin.load() { return pinned }
        guard let secret = try VaultKeychainStore.load() else { return nil }
        let raw = secret.mediaPrivateKey.publicKey.rawRepresentation
        do { try VaultPublicKeyPin.save(raw) } catch { fputs("[Vault] could not pin public key: \(error.localizedDescription)\n", stderr) }
        return raw
    }

    func mediaPrivateKey() throws -> Curve25519.KeyAgreement.PrivateKey {
        lock.lock(); defer { lock.unlock() }
        guard let secret else {
            throw NSError(domain: "TS.Vault", code: 31, userInfo: [NSLocalizedDescriptionKey: "The vault is locked."])
        }
        return secret.mediaPrivateKey
    }
}
