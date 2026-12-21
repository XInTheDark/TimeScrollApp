import Foundation
import LocalAuthentication
import AppKit


@MainActor
final class VaultManager: ObservableObject {
    static let shared = VaultManager()

    @Published private(set) var isVaultEnabled: Bool = false
    @Published private(set) var isUnlocked: Bool = false
    @Published private(set) var queuedCount: Int = 0
    /// User-facing description of the last failed enable/unlock attempt.
    @Published var lastError: String?
    /// Set when the keychain has no vault key (new Mac, reset keychain): unlocking then needs
    /// the recovery passphrase.
    @Published private(set) var needsRecoveryPassphrase: Bool = false

    static let minimumPassphraseLength = 8

    private var inactivityTimer: Timer?
    private var lockInProgress = false

    private init() {
        loadPrefs()
    }

    func loadPrefs() {
        let d = UserDefaults.standard
        if d.object(forKey: "settings.vaultEnabled") != nil {
            isVaultEnabled = d.bool(forKey: "settings.vaultEnabled")
        } else {
            isVaultEnabled = false
        }
        // A launch always starts locked: the lock state is whether `VaultKeys` holds the secret.
        isUnlocked = VaultKeys.shared.isUnlocked
        Self.removeLegacyLockFlags()
        queuedCount = max(0, d.integer(forKey: "vault.queuedCount"))
    }

    /// True when this storage folder holds a vault whose key is not in this Mac's keychain, so
    /// turning encryption on needs that vault's recovery passphrase (or a new vault).
    func enableNeedsExistingPassphrase() -> Bool {
        VaultEnablePlan.needsExistingPassphrase(existing: VaultManifest.load(),
                                                manifestFilePresent: VaultManifest.fileExists(),
                                                stored: try? VaultKeychainStore.load())
    }

    /// Turns the vault on: chooses the key (reusing or recovering an existing vault's), encrypts
    /// the database and verifies it, and only then marks the vault enabled and unlocked. On any
    /// failure the vault stays off and the plaintext database stays in use.
    /// `startNewVault` replaces an existing vault after the user confirmed it; its recovery file is archived.
    @discardableResult
    func enableVault(recoveryPassphrase: String, startNewVault: Bool = false) async -> Bool {
        guard recoveryPassphrase.count >= Self.minimumPassphraseLength else {
            lastError = "The recovery passphrase must be at least \(Self.minimumPassphraseLength) characters."
            return false
        }
        let resumeCapture = AppState.shared.isCapturing
        if resumeCapture { await AppState.shared.stopCaptureIfNeeded() }
        defer { if resumeCapture { Task { await AppState.shared.startCaptureIfNeeded() } } }

        let secret: VaultSecret
        do {
            let existing = VaultManifest.load()
            let filePresent = VaultManifest.fileExists()
            let stored = try VaultKeychainStore.load()
            let (plan, manifest) = try await Task.detached(priority: .userInitiated) {
                let plan = try VaultEnablePlan.resolve(existing: existing, manifestFilePresent: filePresent, stored: stored,
                                                       passphrase: recoveryPassphrase, startNewVault: startNewVault)
                return (plan, try VaultManifest.make(secret: plan.secret, recoveryPassphrase: recoveryPassphrase))
            }.value
            if plan.replacesExistingVault { try VaultManifest.archiveExisting() }
            try manifest.save()
            try VaultKeychainStore.save(plan.secret)
            secret = plan.secret
        } catch {
            fputs("[VaultManager] enable failed: \(error.localizedDescription)\n", stderr)
            lastError = (error as? VaultEnablePlan.Failure)?.errorDescription
                ?? "The encrypted vault could not be enabled. \(error.localizedDescription)"
            return false
        }

        await AppState.shared.pauseAudioForVaultLock()
        // Close the plaintext connection so the file can be migrated to SQLCipher, and keep
        // other code from reopening it in plaintext until the vault state is committed.
        DB.shared.plaintextOpenBlocked = true
        DB.shared.close()
        do {
            try await openEncryptedDatabase(with: secret)
        } catch {
            fputs("[VaultManager] database encryption failed: \(error.localizedDescription)\n", stderr)
            DB.shared.close()
            DB.shared.plaintextOpenBlocked = false
            _ = try? DB.shared.openIfNeeded()
            await AppState.shared.resumeAudioAfterVaultUnlockIfNeeded()
            lastError = "The database could not be encrypted, so encryption was not turned on. Your data is unchanged. \(error.localizedDescription)"
            return false
        }
        persistVaultEnabled(true)
        DB.shared.plaintextOpenBlocked = false
        await completeUnlock(with: secret)
        return true
    }

    /// Decrypts the database back to plaintext and turns the vault off. The key stays in the
    /// keychain so re-enabling can still read media encrypted earlier. If decryption fails the
    /// vault stays on and unlocked.
    func disableVault() async {
        guard isVaultEnabled else { return }
        if !isUnlocked { await unlock() }
        guard isUnlocked, let key = VaultKeys.shared.databaseKey else {
            lastError = "Unlock the vault before turning it off."
            return
        }
        let resumeCapture = AppState.shared.isCapturing
        if resumeCapture { await AppState.shared.stopCaptureIfNeeded() }
        defer { if resumeCapture { Task { await AppState.shared.startCaptureIfNeeded() } } }
        // Captures queued while locked are read with the key, and nothing ingests them once the
        // vault is off: bring them all in first.
        await Task.detached(priority: .userInitiated) { IngestQueue.shared.drainAll() }.value
        // The vault still reads as unlocked during the conversion; an ingest tick then would
        // find the database closed and move valid queued captures to failed/.
        await IngestQueue.shared.stopAsync()
        SQLCipherBridge.shared.close()
        do {
            try await Task.detached(priority: .userInitiated) {
                try SQLCipherBridge.shared.migrateEncryptedToPlaintextIfNeeded(withKey: key)
            }.value
        } catch {
            fputs("[VaultManager] disable failed: \(error.localizedDescription)\n", stderr)
            do {
                try SQLCipherBridge.shared.openWithKey(key)
                IngestQueue.shared.startIngestIfNeeded()
            } catch {
                fputs("[VaultManager] reopen after failed disable: \(error.localizedDescription)\n", stderr)
            }
            lastError = "Encryption could not be turned off, so the vault is still on. \(error.localizedDescription)"
            return
        }
        await performLock()
        persistVaultEnabled(false)
        await AppState.shared.resumeAudioAfterVaultUnlockIfNeeded()
    }

    /// Unlocks with Touch ID / the login password and the key stored in the keychain.
    func unlock(presentingWindow: NSWindow? = nil) async {
        guard isVaultEnabled, !isUnlocked else { return }
        if await recoverIfVaultWasNeverUsable() { return }
        do {
            try await authenticateUser()
            guard let secret = try VaultKeychainStore.load() else {
                needsRecoveryPassphrase = true
                return
            }
            guard VaultManifest.load()?.matches(secret) ?? false else {
                // The keychain holds a different vault's key; fall back to recovery.
                needsRecoveryPassphrase = true
                return
            }
            try await finishUnlock(with: secret)
        } catch {
            fputs("[VaultManager] unlock failed: \(error.localizedDescription)\n", stderr)
            if !Self.isUserCancellation(error) {
                lastError = "The vault could not be unlocked. \(error.localizedDescription)"
            }
        }
    }

    /// Unlocks with the recovery passphrase and restores the key to this Mac's keychain.
    @discardableResult
    func unlock(recoveryPassphrase: String) async -> Bool {
        guard isVaultEnabled, !isUnlocked, let manifest = VaultManifest.load() else { return false }
        do {
            let secret = try await Task.detached(priority: .userInitiated) {
                try manifest.openRecovery(passphrase: recoveryPassphrase)
            }.value
            try await finishUnlock(with: secret)
            do { try VaultKeychainStore.save(secret) } catch {
                lastError = "The vault is unlocked, but its key could not be saved to the keychain, so the next unlock will ask for the recovery passphrase again. \(error.localizedDescription)"
            }
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    /// Opens the encrypted database, then marks the vault unlocked. Throws, leaving the vault
    /// locked, when the database cannot be opened with this key.
    private func finishUnlock(with secret: VaultSecret) async throws {
        try await openEncryptedDatabase(with: secret)
        await completeUnlock(with: secret)
    }

    /// Encrypts a remaining plaintext database (no-op once encrypted) and opens it with the key.
    private func openEncryptedDatabase(with secret: VaultSecret) async throws {
        let key = secret.databaseKey
        try await Task.detached(priority: .userInitiated) {
            try SQLCipherBridge.shared.migratePlaintextIfNeeded(withKey: key)
        }.value
        try SQLCipherBridge.shared.openWithKey(key)
    }

    private func completeUnlock(with secret: VaultSecret) async {
        VaultKeys.shared.install(secret)
        do { try VaultPublicKeyPin.save(secret.mediaPrivateKey.publicKey.rawRepresentation) } catch {
            fputs("[VaultManager] could not pin public key: \(error.localizedDescription)\n", stderr)
        }
        needsRecoveryPassphrase = false
        publishLockState()
        // Finish a storage move whose path rewrite needed the vault key.
        StorageRootRewrite.applyPending()
        VaultFileMigration.schedule()

        // Notify usage and display topology trackers so they can retroactively persist pending intervals
        UsageTracker.shared.onVaultUnlocked()
        DisplayTopologyTracker.shared.onVaultUnlocked()
        IngestQueue.shared.startIngestIfNeeded()
        TimeWarpRecorder.shared.databaseBecameAvailable()
        scheduleInactivityTimer()
        await AppState.shared.resumeAudioAfterVaultUnlockIfNeeded()
    }

    private func authenticateUser() async throws {
        let context = LAContext()
        var policyError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) else {
            throw policyError ?? NSError(domain: "TS.Vault", code: 40, userInfo: [NSLocalizedDescriptionKey: "Authentication is unavailable."])
        }
        try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "unlock the TimeScroll vault")
    }

    /// A vault without a manifest never got key material. If its database is still plaintext,
    /// nothing was ever encrypted: turn it off so the user is not stuck behind an unlock that
    /// can never succeed. An encrypted database without a manifest comes from the pre-v2 vault.
    private func recoverIfVaultWasNeverUsable() async -> Bool {
        guard VaultManifest.load() == nil else { return false }
        if SQLCipherBridge.shared.isDatabaseEncrypted() {
            lastError = "This vault was created by an older TimeScroll version and cannot be opened by this version."
            return true
        }
        fputs("[VaultManager] vault enabled without key material; disabling\n", stderr)
        persistVaultEnabled(false)
        lastError = "The encrypted vault was turned off because its key was never created. Your existing data was never encrypted and remains available."
        await AppState.shared.resumeAudioAfterVaultUnlockIfNeeded()
        await AppState.shared.restartCaptureIfRunning()
        return true
    }

    private func persistVaultEnabled(_ enabled: Bool) {
        isVaultEnabled = enabled
        SettingsStore.shared.vaultEnabled = enabled
        let d = UserDefaults.standard
        d.set(enabled, forKey: "settings.vaultEnabled")
        StoragePaths.setShared(enabled, forKey: "settings.vaultEnabled")
        d.synchronize()
    }

    private static func isUserCancellation(_ error: Error) -> Bool {
        let ns = error as NSError
        guard ns.domain == LAError.errorDomain else { return false }
        return [LAError.userCancel.rawValue, LAError.systemCancel.rawValue, LAError.appCancel.rawValue].contains(ns.code)
    }

    func lock() async {
        guard isUnlocked, !lockInProgress else { return }
        lockInProgress = true
        await AppState.shared.pauseAudioForVaultLock()
        await AudioSegmentProcessor.shared.pauseForVaultLock()
        await performLock()
        lockInProgress = false
    }

    func lockAfterCaptureStoppedForTermination() async {
        await performLock()
    }

    private func performLock() async {
        guard isUnlocked else { return }
        // Ingest stops first: from here to the cleared key nothing suspends, so an unlock can't
        // run in between and have its database closed under it.
        await IngestQueue.shared.stopAsync()
        guard isUnlocked else { return }
        // Forgetting the secret is what locks the vault; every reader sees it from here.
        VaultKeys.shared.clearSecret()
        publishLockState()
        ThumbnailCache.shared.clear()
        SQLCipherBridge.shared.close()
        EmbeddingANNIndexStore.shared.clearMemory()
        EmbeddingMatrixStore.shared.clearMemory()
        ActivitySessionProvider.shared.clearMemory()
        RangeSummaryProvider.shared.cancelRunning()
        inactivityTimer?.invalidate()
        inactivityTimer = nil
    }

    func incrementQueuedCount() {
        queuedCount += 1
        UserDefaults.standard.set(queuedCount, forKey: "vault.queuedCount")
    }

    /// The count is saved only so the next launch can show it before the queue is read.
    func setQueuedCount(_ n: Int) {
        let count = max(0, n)
        guard count != queuedCount else { return }
        queuedCount = count
        UserDefaults.standard.set(count, forKey: "vault.queuedCount")
    }

    /// Mirrors `VaultKeys` into the published flag the UI observes, and tells media caches to
    /// drop what they decrypted. Call right after installing or clearing the secret.
    private func publishLockState() {
        isUnlocked = VaultKeys.shared.isUnlocked
        NotificationCenter.default.post(name: VaultMediaAccess.didChange, object: nil)
    }

    /// Earlier versions kept the lock state in preferences. Nothing reads it now; remove it so
    /// no stale "unlocked" value is left on disk.
    private static func removeLegacyLockFlags() {
        let standard = UserDefaults.standard
        if standard.object(forKey: "vault.isUnlocked") != nil { standard.removeObject(forKey: "vault.isUnlocked") }
        for key in ["vault.isUnlocked", "vault.mediaGeneration"] where StoragePaths.sharedObject(forKey: key) != nil {
            StoragePaths.removeSharedObject(forKey: key)
        }
    }

    /// Polls system idle time so the vault locks after the user stops using the Mac (keyboard,
    /// mouse or trackpad), not at a fixed time after unlocking. The setting is re-read on every
    /// check so changing it applies immediately.
    private func scheduleInactivityTimer() {
        inactivityTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: Self.inactivityCheckInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.lockIfIdle() }
        }
        timer.tolerance = 5
        inactivityTimer = timer
    }

    private static let inactivityCheckInterval: TimeInterval = 30

    private func lockIfIdle() {
        let minutes = UserDefaults.standard.integer(forKey: "settings.autoLockInactivityMinutes")
        guard minutes > 0, isUnlocked else { return }
        let anyInputEvent = CGEventType(rawValue: ~0)!
        let idleSeconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInputEvent)
        guard idleSeconds >= TimeInterval(minutes * 60) else { return }
        Task { await lock() }
    }
}
