import Foundation
import AppKit

enum StorageMigrationError: Error { case failedToCreateDestination }

@MainActor
final class StorageMigrationManager {
    static let shared = StorageMigrationManager()
    private init() {}

    /// Change storage folder to `newRoot`. Optionally move existing data and/or delete the old location.
    /// This method coordinates stopping capture, closing DB, moving files, updating settings, and reopening services.
    func changeLocation(to newRoot: URL, moveExisting: Bool, deleteOld: Bool, onProgress: ((String) -> Void)? = nil) async {
        let oldRoot = StoragePaths.currentRoot()
        // If selecting the exact same location, treat as no-op except persisting bookmark
        let same = Self.normalizedPath(of: oldRoot) == Self.normalizedPath(of: newRoot)
        if same {
            onProgress?("Location unchanged")
            // Persist bookmark if reset to default was used (no bookmark previously)
            StoragePaths.setStorageFolder(newRoot)
            if deleteOld { print("[Storage][INFO] Ignoring delete-old: new location equals current location") }
            return
        }

        let d = UserDefaults.standard
        let vaultOn = (d.object(forKey: "settings.vaultEnabled") != nil) ? d.bool(forKey: "settings.vaultEnabled") : false
        // Moved rows must be rewritten through the encrypted database, which needs the key.
        if moveExisting && vaultOn && !VaultKeys.shared.isUnlocked {
            VaultManager.shared.lastError = "Unlock the vault before moving your data to a new storage folder."
            onProgress?("Unlock the vault first")
            return
        }

        onProgress?("Preparing…")
        let wasCapturing = AppState.shared.isCapturing
        await AppState.shared.stopCaptureIfNeeded()
        // Queued locked captures hold absolute paths in the old root; ingest them before the move
        // so their rows are repointed with the rest.
        if moveExisting { await Task.detached(priority: .userInitiated) { IngestQueue.shared.drainAll() }.value }
        await IngestQueue.shared.stopAsync()
        // Capture stopping ends Time Warp's spans on its own queue; let that write land before the
        // database closes, or it would reopen the file while it is being moved.
        _ = await TimeWarpRecorder.shared.stopForShutdown()
        SQLCipherBridge.shared.close()

        let fm = FileManager.default

        // Ensure we can access both old and new (security scope for old; NSOpenPanel grants new)
        var newAccessStarted = false
        if newRoot.startAccessingSecurityScopedResource() { newAccessStarted = true }

        // Create destination root if needed
        do {
            if !fm.fileExists(atPath: newRoot.path) {
                try fm.createDirectory(at: newRoot, withIntermediateDirectories: true)
            }
        } catch {
            onProgress?("Failed to create destination")
            if newAccessStarted { newRoot.stopAccessingSecurityScopedResource() }
            return
        }

        // Move/copy data
        var outcome = StorageTransfer.Outcome.moved
        if moveExisting {
            // Recorded first, so rows are repointed even if this move is interrupted.
            StorageRootRewrite.record(oldRoot: oldRoot.path, newRoot: newRoot.path)
            onProgress?("Moving data…")
            outcome = await withCheckedContinuation { (cont: CheckedContinuation<StorageTransfer.Outcome, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = StoragePaths.withSecurityScope { StorageTransfer.move(from: oldRoot, to: newRoot) }
                    cont.resume(returning: result)
                }
            }
        }
        let transferComplete = outcome == .moved
        let rolledBack = StoragePaths.withSecurityScope {
            StorageTransfer.keepsOldRoot(outcome, oldRoot: oldRoot, newRoot: newRoot)
        }

        if rolledBack {
            // The database is in the old folder: keep using it, and owe no path rewrite.
            StorageRootRewrite.discard(oldRoot: oldRoot.path, newRoot: newRoot.path)
        } else {
            // Persist new location bookmark + display path
            StoragePaths.setStorageFolder(newRoot)
        }

        // Optionally delete old location. Never delete data that failed to move, and in a
        // user-picked folder only remove TimeScroll's own entries, never the folder itself.
        if rolledBack {
            // Nothing moved: the old folder is still the live one.
        } else if deleteOld && !transferComplete {
            onProgress?("Some data could not be moved; the previous folder was kept.")
        } else if deleteOld {
            onProgress?("Cleaning up old location…")
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .utility).async {
                    StoragePaths.withSecurityScope {
                        let fm2 = FileManager.default
                        if StoragePaths.isDefaultRoot(oldRoot) {
                            if fm2.fileExists(atPath: oldRoot.path) {
                                _ = try? fm2.removeItem(at: oldRoot)
                            }
                        } else {
                            for entry in StoragePaths.storageEntries(in: oldRoot) {
                                _ = try? fm2.removeItem(at: entry)
                            }
                        }
                    }
                    cont.resume()
                }
            }
        }

        if newAccessStarted { newRoot.stopAccessingSecurityScopedResource() }

        // Reopen DB and restart services
        let unlocked = VaultKeys.shared.isUnlocked
        // The vault manifest moved with the storage root; reload the cached public key from it.
        VaultKeys.shared.reloadPublicKey()
        var reopened = true
        if vaultOn && unlocked, let key = VaultKeys.shared.databaseKey {
            do { try SQLCipherBridge.shared.openWithKey(key) } catch {
                reopened = false
                fputs("[StorageMigration] encrypted reopen failed: \(error.localizedDescription)\n", stderr)
            }
        } else if !vaultOn {
            reopened = (try? DB.shared.openIfNeeded()) != nil
        }
        // Repoint stored paths at the new root before anything reads or ingests them.
        let rewritten = reopened && StorageRootRewrite.applyPending()
        if vaultOn && unlocked { IngestQueue.shared.startIngestIfNeeded() }
        if wasCapturing { await AppState.shared.startCaptureIfNeeded() }
        if rolledBack {
            VaultManager.shared.lastError = outcome == .partial
                ? "Your data couldn't be moved, so the storage folder wasn't changed. Some recordings couldn't be put back and are still in the new folder."
                : "Your data couldn't be moved, so the storage folder wasn't changed."
            return
        }
        if moveExisting && (!rewritten || !Self.recentMediaResolves()) {
            VaultManager.shared.lastError = "Your data was moved, but some recordings could not be found at the new location yet. TimeScroll will retry the next time the vault is unlocked."
        }
        onProgress?(transferComplete ? "Done" : "Done. Some data could not be moved and was left in the previous folder.")
    }

    /// Spot-checks the newest stored media paths after a move. A few may legitimately be
    /// missing (a capture lost to a crash), so most, not all, must exist.
    private static func recentMediaResolves() -> Bool {
        guard let paths = try? DB.shared.recentMediaPaths(limit: 20) else { return false }
        let existing = StoragePaths.withSecurityScope {
            paths.filter { FileManager.default.fileExists(atPath: $0) }.count
        }
        return paths.isEmpty || existing * 2 >= paths.count
    }

    nonisolated private static func normalizedPath(of url: URL) -> String {
        return url.resolvingSymlinksInPath().standardizedFileURL.path
    }
}
