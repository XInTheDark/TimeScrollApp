import Darwin
import Foundation

extension StoragePaths {
    private struct SharedStateFileStamp: Equatable {
        let path: String
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let mtimeSec: Int
        let mtimeNsec: Int
    }

    private final class SharedStateCache: @unchecked Sendable {
        var ensuredSharedDirPath: String?
        var stamp: SharedStateFileStamp?
        var values: [String: Any] = [:]
        var isLoaded = false
    }

    // Accessed only on `sharedStateQueue`.
    private static let fallbackCache = SharedStateCache()

    static func sharedLogURL(filename: String) -> URL {
        let logsDir = sharedSupportRoot().appendingPathComponent("Logs", isDirectory: true)
        if !FileManager.default.fileExists(atPath: logsDir.path) {
            try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        }
        return logsDir.appendingPathComponent(filename)
    }

    private static func sharedStateURL() -> URL {
        let sharedDir = sharedSupportRoot().appendingPathComponent(sharedSubdirectoryName, isDirectory: true)
        let dirPath = sharedDir.path
        if fallbackCache.ensuredSharedDirPath != dirPath {
            if !FileManager.default.fileExists(atPath: dirPath) {
                try? FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)
            }
            fallbackCache.ensuredSharedDirPath = dirPath
        }
        return sharedDir.appendingPathComponent(sharedStateFilename)
    }

    private static func fileStamp(atPath path: String) -> SharedStateFileStamp? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return SharedStateFileStamp(
            path: path,
            device: st.st_dev,
            inode: st.st_ino,
            size: st.st_size,
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec
        )
    }

    /// Nil when the file exists but couldn't be read.
    private static func readFallbackSharedState() -> [String: Any]? {
        let url = sharedStateURL()
        let currentStamp = fileStamp(atPath: url.path)
        if fallbackCache.isLoaded, fallbackCache.stamp == currentStamp {
            return fallbackCache.values
        }
        let loaded: [String: Any]
        if currentStamp == nil {
            loaded = [:]
        } else if let data = try? Data(contentsOf: url),
                  let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                  let dict = plist as? [String: Any] {
            loaded = dict
        } else {
            // Not remembered as "empty": the next write would replace every setting with one key.
            fallbackCache.isLoaded = false
            return nil
        }
        fallbackCache.stamp = currentStamp
        fallbackCache.values = loaded
        fallbackCache.isLoaded = true
        return loaded
    }

    private static func writeFallbackSharedState(_ state: [String: Any]) {
        let url = sharedStateURL()
        guard let data = try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0) else {
            return
        }

        let tmp = url.appendingPathExtension("tmp")
        do {
            try data.write(to: tmp, options: .atomic)
            if FileManager.default.fileExists(atPath: url.path) {
                let _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: url)
            }
            fallbackCache.stamp = fileStamp(atPath: url.path)
            fallbackCache.values = state
            fallbackCache.isLoaded = true
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            fallbackCache.isLoaded = false
            fallbackCache.stamp = nil
        }
    }

    static func sharedObject(forKey key: String) -> Any? {
        if canUseManagedAppGroupAccess() {
            return (UserDefaults(suiteName: appGroupID) ?? .standard).object(forKey: key)
        }

        return sharedStateQueue.sync {
            readFallbackSharedState()?[key]
        }
    }

    static func sharedData(forKey key: String) -> Data? {
        sharedObject(forKey: key) as? Data
    }

    static func sharedString(forKey key: String) -> String? {
        sharedObject(forKey: key) as? String
    }

    static func sharedBool(forKey key: String) -> Bool {
        if let value = sharedObject(forKey: key) as? Bool {
            return value
        }
        if let number = sharedObject(forKey: key) as? NSNumber {
            return number.boolValue
        }
        return false
    }

    static func setShared(_ value: Any?, forKey key: String) {
        if canUseManagedAppGroupAccess() {
            let defaults = UserDefaults(suiteName: appGroupID) ?? .standard
            defaults.set(value, forKey: key)
            return
        }

        sharedStateQueue.sync {
            guard var state = readFallbackSharedState() else {
                fputs("[StoragePaths] shared settings unreadable; \(key) not saved\n", stderr)
                return
            }
            if let value {
                state[key] = value
            } else {
                state.removeValue(forKey: key)
            }
            writeFallbackSharedState(state)
        }
    }

    static func removeSharedObject(forKey key: String) {
        setShared(nil, forKey: key)
    }

    static func synchronizeShared() {
        if canUseManagedAppGroupAccess() {
            (UserDefaults(suiteName: appGroupID) ?? .standard).synchronize()
        }
    }
}
