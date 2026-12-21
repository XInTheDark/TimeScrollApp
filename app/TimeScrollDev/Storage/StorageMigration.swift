import Foundation
import AppKit

enum StorageMigrationError: Error { case failedToCreateDestination }

@MainActor
final class StorageMigrationManager {
    static let shared = StorageMigrationManager()
    private init() {}

    /// True from the moment services stop for a move until they are running again.
    private(set) var isChangingLocation = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    /// Returns once no move is in progress. Quitting waits on this: a process that exits while
    /// files are on the move leaves the database and its media split across two folders.
    func waitUntilIdle() async {
        guard isChangingLocation else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    private func finishChangingLocation() {
        isChangingLocation = false
        let waiters = idleWaiters
        idleWaiters = []
        for waiter in waiters { waiter.resume() }
    }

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

        // The data is already in two folders; that has to be settled before it can go anywhere.
        if StorageMoveRecovery.isBlocking {
            VaultManager.shared.lastError = "Finish the move that is already under way before choosing another folder."
            onProgress?("Another move is unfinished")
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

        let fm = FileManager.default

        // Ensure we can access both old and new (security scope for old; NSOpenPanel grants new)
        var newAccessStarted = false
        if newRoot.startAccessingSecurityScopedResource() { newAccessStarted = true }

        // Before anything is stopped or closed: a folder that can't be made leaves the app as it was.
        do {
            if !fm.fileExists(atPath: newRoot.path) {
                try fm.createDirectory(at: newRoot, withIntermediateDirectories: true)
            }
        } catch {
            onProgress?("Failed to create destination")
            VaultManager.shared.lastError = "The new storage folder couldn’t be created, so the storage folder wasn’t changed. \(error.localizedDescription)"
            if newAccessStarted { newRoot.stopAccessingSecurityScopedResource() }
            return
        }

        // Written before any file moves, so a move the process does not survive can be finished.
        let journal = StorageMoveJournal.shared
        if moveExisting {
            do {
                try journal.begin(oldRoot: oldRoot.path, newRoot: newRoot.path)
            } catch {
                onProgress?("Could not start the move")
                VaultManager.shared.lastError = "The move couldn’t be started, so the storage folder wasn’t changed. \(error.localizedDescription)"
                if newAccessStarted { newRoot.stopAccessingSecurityScopedResource() }
                return
            }
        }

        isChangingLocation = true
        defer { finishChangingLocation() }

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
        // Nothing may reopen the database while its file is on the move: a maintenance pass doing
        // so would create an empty one in the old folder and leave it as the open connection.
        DB.shared.plaintextOpenBlocked = true

        // Move/copy data
        var outcome = StorageTransfer.Outcome.moved
        if moveExisting {
            // Recorded first, so rows are repointed even if this move is interrupted.
            StorageRootRewrite.record(oldRoot: oldRoot.path, newRoot: newRoot.path)
            onProgress?("Moving data…")
            outcome = await withCheckedContinuation { (cont: CheckedContinuation<StorageTransfer.Outcome, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = StoragePaths.withSecurityScope {
                        StorageTransfer.move(from: oldRoot, to: newRoot, onStart: { journal.markStarted($0) })
                    }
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
        // Only now: until the folder in use is settled, a relaunch must still find the move.
        if moveExisting { journal.clear() }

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
        let rewritten = reopenDatabase(vaultOn: vaultOn)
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

    /// Opens the database in the root now in use and repoints stored paths at it, before anything
    /// reads or ingests them. Returns whether the paths are rewritten; with the vault locked they
    /// wait for the next unlock.
    private func reopenDatabase(vaultOn: Bool) -> Bool {
        DB.shared.plaintextOpenBlocked = false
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
        let rewritten = reopened && StorageRootRewrite.applyPending()
        if vaultOn && unlocked { IngestQueue.shared.startIngestIfNeeded() }
        return rewritten
    }

    // MARK: - A move cut short

    /// Finishes the move a killed process left part-way (see `StorageMoveRecovery`), then switches
    /// to the new folder. On failure nothing is switched and the move stays waiting, so it can be
    /// tried again once whatever was in the way (usually a drive not connected) is fixed.
    /// Returns nil when the data is all in the new folder, else what to tell the user.
    func finishInterruptedMove() async -> String? {
        guard let move = StorageMoveRecovery.interruptedMove else { return nil }
        let oldRoot = URL(fileURLWithPath: move.oldRoot, isDirectory: true)
        let newRoot = URL(fileURLWithPath: move.newRoot, isDirectory: true)
        // Never created here: on a volume that is not connected, that would make a folder of the
        // same name somewhere else.
        guard FileManager.default.fileExists(atPath: newRoot.path) else {
            return "The folder your data was being moved to can’t be found. Connect the drive it is on, then try again.\n\n\(newRoot.path)"
        }

        isChangingLocation = true
        defer { finishChangingLocation() }
        await AppState.shared.stopCaptureIfNeeded()
        await IngestQueue.shared.stopAsync()
        _ = await TimeWarpRecorder.shared.stopForShutdown()
        SQLCipherBridge.shared.close()

        let journal = StorageMoveJournal.shared
        let finished = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = StoragePaths.withSecurityScope {
                    StorageTransfer.resume(from: oldRoot, to: newRoot, started: Set(move.started),
                                           onStart: { journal.markStarted($0) })
                }
                cont.resume(returning: result)
            }
        }
        guard finished else {
            return "Your data couldn’t be moved the rest of the way. Part of it is in each of these folders, and nothing was deleted.\n\n\(oldRoot.path)\n\(newRoot.path)"
        }

        StoragePaths.setStorageFolder(newRoot)
        journal.clear()
        StorageMoveRecovery.resolve()
        _ = reopenDatabase(vaultOn: SettingsStore.shared.vaultEnabled)
        return nil
    }

    /// Gives up on the move and carries on in the old folder. What already moved stays in the new
    /// folder, untouched, and is not part of the history shown.
    func abandonInterruptedMove() {
        guard let move = StorageMoveRecovery.interruptedMove else { return }
        StorageRootRewrite.discard(oldRoot: move.oldRoot, newRoot: move.newRoot)
        StorageMoveJournal.shared.clear()
        StorageMoveRecovery.resolve()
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
