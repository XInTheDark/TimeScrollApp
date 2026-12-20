import Foundation
import AppKit
import Security

/// Centralized file locations for DB, snapshots, vault and queues.
/// Resolves to a user-selected folder if configured (via security-scoped bookmark),
/// otherwise defaults to Application Support/TimeScroll.
enum StoragePaths {
    // UserDefaults keys (also used by background workers)
    static let bookmarkKey = "settings.storageFolderBookmark"
    static let storageDisplayPathKey = "settings.storageFolderPath"
    // Backup (external) storage keys
    static let backupBookmarkKey = "settings.backupFolderBookmark"
    static let backupDisplayPathKey = "settings.backupFolderPath"

    // App Group identifier used when the app is Apple-signed with the matching entitlement.
    // Public/local builds must NOT fall back to ~/Library/Group Containers/... because macOS
    // treats that as protected "other apps' data" and will repeatedly prompt for access.
    static let appGroupID = "group.com.muzhen.TimeScroll.shared"
    static let sharedStateQueue = DispatchQueue(label: "TimeScroll.StoragePaths.SharedState")
    static let sharedStateFilename = "shared-settings.plist"
    static let sharedSubdirectoryName = "Shared"

    // Helper-discoverable marker for active storage root
    static let markerFile: URL = {
        defaultRoot().appendingPathComponent(".storage-root-path.txt")
    }()

    static let groupMarkerFile: URL = {
        let sharedDir = sharedSupportRoot().appendingPathComponent(sharedSubdirectoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)
        return sharedDir.appendingPathComponent(".storage-root-path.txt")
    }()

    static func sharedSupportRoot() -> URL {
        if let container = managedAppGroupContainerURL() {
            return container
        }

        let manual = unmanagedSharedSupportRoot()
        if !FileManager.default.fileExists(atPath: manual.path) {
            try? FileManager.default.createDirectory(at: manual, withIntermediateDirectories: true)
        }
        return manual
    }

    private static func unmanagedSharedSupportRoot() -> URL {
        if TestHostEnvironment.isRunningUnitTests {
            return TestHostEnvironment.isolatedSharedSupportRoot
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("TimeScrollShared", isDirectory: true)
    }

    /// Returns the current storage root URL. If a security-scoped bookmark is stored,
    /// this resolves it; otherwise returns ~/Library/Application Support/TimeScroll.
    static func currentRoot() -> URL {
        // An older build could persist both a bookmark and display path under the
        // manually-addressed Group Containers directory. Resolve that known path
        // before touching the bookmark: on ad-hoc builds, resolving it is what
        // repeatedly triggers macOS's "access data from other apps" prompt.
        if let rawPath = sharedString(forKey: storageDisplayPathKey) {
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = normalizeStoragePathIfNeeded(trimmed)
            if normalized != trimmed {
                removeSharedObject(forKey: bookmarkKey)
                setShared(normalized, forKey: storageDisplayPathKey)
                synchronizeShared()
                return URL(fileURLWithPath: normalized, isDirectory: true)
            }
        }
        if let bd = sharedData(forKey: bookmarkKey) {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bd, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale) {
                let normalized = normalizeStoragePathIfNeeded(url.path)
                if normalized != url.path {
                    removeSharedObject(forKey: bookmarkKey)
                    setShared(normalized, forKey: storageDisplayPathKey)
                    synchronizeShared()
                    return URL(fileURLWithPath: normalized, isDirectory: true)
                }
                if stale {
                    _ = refreshBookmark(for: url)
                }
                return url
            }
        }
        if let stored = normalizedStoredRootURL() {
            return stored
        }
        return defaultRoot()
    }

    /// Default root under the managed App Group container when available,
    /// otherwise under the manually-managed shared directory.
    static func defaultRoot() -> URL {
        let base = sharedSupportRoot()
        fputs("[StoragePaths] Using shared support root: \(base.path)\n", stderr)
        return base.appendingPathComponent("TimeScroll", isDirectory: true)
    }

    /// Top-level entries TimeScroll creates inside a storage root.
    static let ownedRootEntryNames = [
        "db.sqlite", "db.sqlite-wal", "db.sqlite-shm", "db.sqlite-journal",
        "db.sqlite.enc.tmp", "db.sqlite.plain.tmp",
        "Snapshots", "Videos", "IngestQueue", "Audio", "Vault", "VectorIndex"
    ]

    /// The entries to move or delete when relocating or erasing a storage root. The default root
    /// belongs to TimeScroll entirely; a custom root is whatever folder the user picked (possibly
    /// one holding unrelated files, like ~/Documents), so only TimeScroll's own entries count there.
    static func storageEntries(in root: URL) -> [URL] {
        let fm = FileManager.default
        if isDefaultRoot(root),
           let all = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            return all
        }
        return ownedRootEntryNames
            .map { root.appendingPathComponent($0) }
            .filter { fm.fileExists(atPath: $0.path) }
    }

    /// True for the app-managed default location (current or legacy), which holds nothing else.
    static func isDefaultRoot(_ root: URL) -> Bool {
        func normalized(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }
        let path = normalized(root)
        return [defaultRoot(), legacyDefaultRoot()].contains { normalized($0) == path }
    }

    /// Returns the URL for the SQLite database file under the current root.
    static func dbURL() -> URL { currentRoot().appendingPathComponent("db.sqlite") }

    /// Snapshots directory under the current root.
    static func snapshotsDir() -> URL { currentRoot().appendingPathComponent("Snapshots", isDirectory: true) }

    /// HEVC video chunks directory under the current root.
    static func videosDir() -> URL { currentRoot().appendingPathComponent("Videos", isDirectory: true) }

    /// Encrypted HEVC segments directory under the current root.
    /// As of the simplified design, encrypted and plaintext segments share the same Videos/ folder.
    static func videosEncDir() -> URL { videosDir() }

    /// Ingest queue directory under the current root (for encrypted mode).
    static func ingestQueueDir() -> URL { currentRoot().appendingPathComponent("IngestQueue", isDirectory: true) }

    /// Audio capture directory under the current root.
    static func audioDir() -> URL { currentRoot().appendingPathComponent("Audio", isDirectory: true) }

    /// Vault directory under the current root (keys and related state).
    static func vaultDir() -> URL { currentRoot().appendingPathComponent("Vault", isDirectory: true) }

    /// ANN/vector index cache directory under the current root.
    static func vectorIndexDir() -> URL { currentRoot().appendingPathComponent("VectorIndex", isDirectory: true) }

    /// Shared Vault directory used by both the main app and the MCP helper.
    static func sharedVaultDir() -> URL {
        sharedSupportRoot().appendingPathComponent("Vault", isDirectory: true)
    }

    static func managedAppGroupContainerURL() -> URL? {
        guard canUseManagedAppGroupAccess() else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
    }

    static func canUseManagedAppGroupAccess() -> Bool {
        if TestHostEnvironment.isRunningUnitTests { return false }
        return cachedManagedAppGroupAccess
    }

    private static let cachedManagedAppGroupAccess: Bool = {
        hasValidTeamIdentifier() && hasManagedAppGroupEntitlement()
    }()

    static func hasManagedAppGroupEntitlement() -> Bool {
        guard let task = SecTaskCreateFromSelf(kCFAllocatorDefault) else { return false }
        guard let value = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) else {
            return false
        }

        if let groups = value as? [String] {
            return groups.contains(appGroupID)
        }

        if CFGetTypeID(value) == CFArrayGetTypeID() {
            let cfArray = unsafeBitCast(value, to: CFArray.self)
            for index in 0..<CFArrayGetCount(cfArray) {
                if let raw = CFArrayGetValueAtIndex(cfArray, index) {
                    let candidate = unsafeBitCast(raw, to: CFString.self) as String
                    if candidate == appGroupID {
                        return true
                    }
                }
            }
        }

        return false
    }

    /// Check if the app is signed with a valid Team Identifier.
    /// Ad-hoc signed apps have no Team ID and can't persist TCC permissions.
    static func hasValidTeamIdentifier() -> Bool {
        guard let bundleURL = Bundle.main.bundleURL as CFURL? else { return false }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL, [], &code) == errSecSuccess,
              let staticCode = code else { return false }

        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let signingInfo = info as? [String: Any] else { return false }

        if let teamID = signingInfo[kSecCodeInfoTeamIdentifier as String] as? String, !teamID.isEmpty {
            return true
        }
        return false
    }
}
