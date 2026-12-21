import Foundation
import SwiftUI
import CoreGraphics

final class IngestQueue: @unchecked Sendable {
    static let shared = IngestQueue()
    private init() { ensureDir() }

    struct Record: Codable {
        let snapshotPath: String
        let startedAtMs: Int64
        let appBundleId: String?
        let appName: String?
        let bytes: Int64
        let width: Int
        let height: Int
        let format: String
        let hash64: Int64
        let ocrText: String
        let ocrBoxes: [OCRLine]
        let thumbPath: String?
        let displayKey: String?
        let displayInfo: DisplayInfo?
        let frontAppBundleId: String?
        let frontAppName: String?
    }

    /// Draining runs here, never on the main thread: a long locked period can leave thousands of
    /// records, and each one is decrypted, decoded and written to the database.
    private let drainQueue = DispatchQueue(label: "TimeScroll.IngestQueue", qos: .utility)
    private let gate = IngestDrainGate()
    private static let batchSize = 200
    /// Longest `stop()` waits for a record being written to finish.
    private static let stopTimeout: TimeInterval = 5
    private let fm = FileManager.default
    private var dir: URL { StoragePaths.ingestQueueDir() }

    private func ensureDir() {
        StoragePaths.withSecurityScope {
            if !fm.fileExists(atPath: dir.path) { try? fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        }
    }

    func enqueue(path: URL,
                 startedAtMs: Int64,
                 appBundleId: String?,
                 appName: String?,
                 bytes: Int64,
                 width: Int,
                 height: Int,
                 format: String,
                 hash64: Int64,
                 ocrText: String,
                 ocrBoxes: [OCRLine],
                 thumbPath: String?,
                 displayKey: String? = nil,
                 displayInfo: DisplayInfo? = nil,
                 frontAppBundleId: String? = nil,
                 frontAppName: String? = nil) throws {
        ensureDir()
        let rec = Record(snapshotPath: path.path, startedAtMs: startedAtMs, appBundleId: appBundleId, appName: appName, bytes: bytes, width: width, height: height, format: format, hash64: hash64, ocrText: ocrText, ocrBoxes: ocrBoxes, thumbPath: thumbPath, displayKey: displayKey, displayInfo: displayInfo, frontAppBundleId: frontAppBundleId, frontAppName: frontAppName)
        let clear = try JSONEncoder().encode(rec)
        let data = try FileCrypter.shared.encryptData(clear, timestampMs: startedAtMs)
        try StoragePaths.withSecurityScope {
            let nonce = UUID().uuidString.prefix(8)
            let name = Self.tsFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(startedAtMs)/1000)) + "-\(nonce).iq1"
            let url = dir.appendingPathComponent(name)
            // Names are unique, so an atomic write is the whole commit. A failure throws, so the
            // capture is never reported as queued when nothing was saved.
            try data.write(to: url, options: Data.WritingOptions.atomic)
            // Update queued count to reflect actual number of records present
            if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
                publishQueuedCount(files.filter { $0.pathExtension == "iq1" }.count)
            }
        }
        // A capture that began while locked can finish after the vault unlocked.
        requestDrain()
    }

    /// Ingests queued records in the background until none are left. Called when the vault unlocks.
    func startIngestIfNeeded() {
        if gate.enable() { drainQueue.async { self.drainUntilEmpty() } }
    }

    /// Stops ingesting, and waits briefly for a record being written so it is not cut off by the
    /// database closing (it would be moved to failed/).
    func stop() {
        gate.disable()
        let idle = DispatchSemaphore(value: 0)
        drainQueue.async { idle.signal() }
        if idle.wait(timeout: .now() + Self.stopTimeout) == .timedOut {
            fputs("[IngestQueue] stop timed out waiting for a record to finish\n", stderr)
        }
    }

    /// Async counterpart to `stop()` so `@MainActor` callers (vault lock, app termination) wait
    /// without blocking the main thread.
    func stopAsync(timeout: TimeInterval = stopTimeout) async {
        gate.disable()
        let finished = await AsyncQueueWaiter.run(on: drainQueue, timeout: timeout) {}
        if !finished {
            fputs("[IngestQueue] stop timed out waiting for a record to finish\n", stderr)
        }
    }

    /// Ingests every queued record now, stopping once a pass makes no progress (records that
    /// fail move to `failed/`).
    func drainAll() {
        drainQueue.sync { while drainBatch(continueWhile: { true }) > 0 {} }
    }

    private func requestDrain() {
        if gate.request() { drainQueue.async { self.drainUntilEmpty() } }
    }

    // On `drainQueue`.
    private func drainUntilEmpty() {
        repeat {
            while gate.isEnabled, drainBatch(continueWhile: { self.gate.isEnabled }) > 0 {}
        } while gate.finishPass()
    }

    /// Ingests up to `batchSize` records, oldest first. Returns how many it handled (stored, found
    /// already stored, or moved to failed/); 0 when nothing is left or nothing could be handled.
    // On `drainQueue`.
    private func drainBatch(continueWhile shouldContinue: () -> Bool) -> Int {
        guard VaultKeys.shared.isUnlocked else { return 0 }
        let records = queuedRecords()
        guard !records.isEmpty else {
            publishQueuedCount(0)
            return 0
        }
        var handled = 0
        var stored = 0
        for url in records.prefix(Self.batchSize) {
            guard shouldContinue() else { break }
            do {
                if try ingest(url) { stored += 1 }
                handled += 1
            } catch {
                // Stopped meanwhile, or the vault locked under this drain (which clears the key and
                // closes the database): the record is fine and stays queued for the next unlock.
                // Only a record that fails with the vault open is set aside.
                guard shouldContinue(), VaultKeys.shared.isUnlocked else { break }
                if moveToFailed(url) { handled += 1 }
            }
        }
        // Notify UI that snapshot rows were inserted while previously locked.
        if stored > 0 { Task { @MainActor in AppState.shared.lastSnapshotTick &+= 1 } }
        publishQueuedCount(queuedRecords().count)
        return handled
    }

    /// Stores one record's row and removes its file. False when the row was already stored: a
    /// crash between the insert and the removal must not store it twice.
    private func ingest(_ url: URL) throws -> Bool {
        let blob = try StoragePaths.withSecurityScope { try Data(contentsOf: url) }
        let rec = try JSONDecoder().decode(Record.self, from: FileCrypter.shared.decryptData(blob))
        let alreadyStored = try DB.shared.snapshotExists(startedAtMs: rec.startedAtMs, path: rec.snapshotPath)
        if !alreadyStored {
            if let displayInfo = rec.displayInfo {
                try? DB.shared.upsertDisplay(displayInfo)
                // Capture started while the vault was locked, so this is the first chance.
                DB.shared.adoptLegacyDisplayKeys(for: [displayInfo])
            }
            _ = try DB.shared.insertSnapshot(
                startedAtMs: rec.startedAtMs,
                path: rec.snapshotPath,
                text: rec.ocrText,
                appBundleId: rec.appBundleId,
                appName: rec.appName,
                boxes: rec.ocrBoxes,
                bytes: rec.bytes,
                width: rec.width,
                height: rec.height,
                format: rec.format,
                hash64: rec.hash64,
                thumbPath: rec.thumbPath,
                displayKey: rec.displayKey ?? rec.displayInfo?.key,
                frontAppBundleId: rec.frontAppBundleId,
                frontAppName: rec.frontAppName
            )
            // The capture may belong to a day whose stats or summary already exist.
            try? DB.shared.invalidateSummaries(captureAtMs: rec.startedAtMs)
        }
        // Throws when the file stays, so the record moves to failed/ instead of being found again.
        try StoragePaths.withSecurityScope { try fm.removeItem(at: url) }
        return !alreadyStored
    }

    private func moveToFailed(_ url: URL) -> Bool {
        let failedDir = dir.appendingPathComponent("failed", isDirectory: true)
        return StoragePaths.withSecurityScope {
            if !fm.fileExists(atPath: failedDir.path) { try? fm.createDirectory(at: failedDir, withIntermediateDirectories: true) }
            return (try? fm.moveItem(at: url, to: failedDir.appendingPathComponent(url.lastPathComponent))) != nil
        }
    }

    private func queuedRecords() -> [URL] {
        let files = StoragePaths.withSecurityScope {
            (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        }
        return files.filter { $0.pathExtension == "iq1" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Hands the count to the vault manager on the main queue, in the order counts were taken.
    /// Never waits for main: `stop()` may be holding the main thread while it waits for this queue.
    private func publishQueuedCount(_ count: Int) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { VaultManager.shared.setQueuedCount(count) }
        }
    }

    private static let tsFormatter: DateFormatter = {
        let df = DateFormatter(); df.dateFormat = "yyyyMMdd-HHmmss"
        return df
    }()
}
