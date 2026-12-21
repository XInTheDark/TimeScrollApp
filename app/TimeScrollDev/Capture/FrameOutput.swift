import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreVideo
import AppKit

final class FrameOutput: NSObject, SCStreamOutput {
    // Cadence gating
    var lastEvaluatedPTS: CMTime = .invalid
    var lastPersistedPTS: CMTime = .invalid
    private let evaluationGate = DispatchSemaphore(value: 1)

    // Adaptive interval
    var currentInterval: CFTimeInterval = 0
    var baseInterval: CFTimeInterval {
        let v = UserDefaults.standard.double(forKey: "settings.captureMinInterval")
        return CFTimeInterval(v > 0 ? v : SettingsStore.defaultCaptureMinInterval)
    }
    var maxInterval: CFTimeInterval {
        let v = UserDefaults.standard.double(forKey: "settings.adaptiveMaxInterval")
        return CFTimeInterval(v > 0 ? v : SettingsStore.defaultAdaptiveMaxInterval)
    }

    // Work infra
    let workQueue = DispatchQueue(label: "TimeScroll.Capture.Work", qos: .utility)
    // Dedicated serial queue for OCR so it does not contend with encode path
    let ocrQueue = DispatchQueue(label: "TimeScroll.OCR", qos: .utility)
    /// Called after a snapshot is saved, with its file and capture time.
    let onSnapshot: (URL, Int64) -> Void
    let encoder = ImageEncoder()
    let hasher = ImageHasher()
    let hevcStore: HEVCVideoStore

    // Dedup/adaptive
    var lastHash: UInt64?
    var lastGrid: LumaGridSignature?
    /// Frontmost app + focused window title of the last persisted frame.
    var lastFrontContext: String?
    /// "Active display" mode: frames persist only while this returns true. Nil captures always.
    let isActiveDisplay: (() -> Bool)?
    let excludedAppGate: ExcludedAppGate?
    var wasActiveDisplay = false
    var stableCount: Int = 0
    /// Set when a snapshot is appended to the HEVC segment; the next skipped frame flushes it.
    var needsHEVCFlushFrame = false
    /// Last snapshot whose Accessibility text was indexed in full, with its normalized lines.
    var lastTextAnchor: (id: Int64, fingerprint: TextFingerprint, lines: Set<String>)?
    /// Global bounds of the captured display, used to place Accessibility text boxes.
    let displayBounds: CGRect
    /// Stable identity and metadata for the display this stream captures.
    let displayInfo: DisplayInfo?
    /// Optional per-display app resolver (only active during multi-display capture).
    let displayAppResolver: DisplayAppResolver?
    /// Accessibility text per window on this display, reused while a window is unchanged on screen.
    let axTextCache = AXWindowTextCache()
    /// Apps read on this display in recent captures, for when Direct mode may ask for their tree.
    let axAppSightings = AXAppSightings()

    // Thermal governance
    var lastThermalState: ProcessInfo.ThermalState = .nominal
    var lastThermalAdjustAt: TimeInterval = 0
    var suppressPostersUntil: TimeInterval = 0
    var lastReportedProbeInterval: CFTimeInterval = 0

    // App-switch capture (system uptime seconds)
    var appSwitchSettlesAt: TimeInterval?
    /// Starts open so "capture only after changes" records the screen when capture begins.
    var appSwitchWindowEndsAt: TimeInterval = ProcessInfo.processInfo.systemUptime + FrameOutput.appSwitchCaptureWindow

    var ocrService: OCRService?
    let onProbeIntervalChanged: (CFTimeInterval) -> Void

    enum PersistOutcome {
        case saved(url: URL, bytes: Int64, width: Int, height: Int, thumbPath: String?)
        case queuedWhileLocked
        case skippedWhileLocked
    }

    init(onSnapshot: @escaping (URL, Int64) -> Void,
         hevcStore: HEVCVideoStore,
         displayBounds: CGRect,
         displayInfo: DisplayInfo? = nil,
         displayAppResolver: DisplayAppResolver? = nil,
         isActiveDisplay: (() -> Bool)? = nil,
         excludedAppGate: ExcludedAppGate? = nil,
         onProbeIntervalChanged: @escaping (CFTimeInterval) -> Void = { _ in }) {
        self.onSnapshot = onSnapshot
        self.hevcStore = hevcStore
        self.displayBounds = displayBounds
        self.displayInfo = displayInfo
        self.displayAppResolver = displayAppResolver
        self.isActiveDisplay = isActiveDisplay
        self.excludedAppGate = excludedAppGate
        self.onProbeIntervalChanged = onProbeIntervalChanged
        super.init()
        currentInterval = baseInterval
        reportProbeIntervalIfNeeded(force: true)
    }

    func desiredProbeInterval() -> CFTimeInterval {
        if isIdleBetweenAppSwitchWindows { return 5.0 }
        let desired = currentInterval / 2.0
        return min(5.0, max(0.5, desired))
    }

    func reportProbeIntervalIfNeeded(force: Bool = false) {
        let desired = desiredProbeInterval()
        if !force, abs(desired - lastReportedProbeInterval) < 0.25 { return }
        lastReportedProbeInterval = desired
        onProbeIntervalChanged(desired)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of outputType: SCStreamOutputType) {
        guard outputType == .screen, let pixelBuffer = sb.imageBuffer else { return }
        guard evaluationGate.wait(timeout: .now()) == .success else { return }
        var handedOff = false
        defer { if !handedOff { evaluationGate.signal() } }

        if let isActiveDisplay {
            guard isActiveDisplay() else {
                wasActiveDisplay = false
                return
            }
            if !wasActiveDisplay {
                // Another display was shown meanwhile, so record this one even if it is unchanged.
                wasActiveDisplay = true
                lastHash = nil
                lastGrid = nil
            }
        }

        // Lightweight thermal governance check (every ~1s)
        applyThermalGovernorIfNeeded()

        // Clamp currentInterval to reflect any preference changes immediately
        let bInt = baseInterval
        let mInt = maxInterval
        if currentInterval < bInt || currentInterval > mInt {
            currentInterval = min(mInt, max(bInt, currentInterval))
            reportProbeIntervalIfNeeded(force: true)
        }

        let appSwitch = appSwitchGate(mode: SettingsStore.AppSwitchCaptureMode.current())
        if appSwitch == .skip { return }

        // Gate evaluation cadence by PTS
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        if lastEvaluatedPTS.isValid && appSwitch != .captureNow {
            let delta = CMTimeGetSeconds(CMTimeSubtract(pts, lastEvaluatedPTS))
            if delta < currentInterval { return }
        }
        let processing = UserDefaults.standard.string(forKey: "settings.textProcessingMode") ?? SettingsStore.defaultTextProcessingMode.rawValue
        if processing == SettingsStore.TextProcessingMode.ocr.rawValue, Indexer.shared.isOCRCoolingDown { return }

        // Privacy handled via SCContentFilter exclusions at the stream level; this covers the gap
        // until the filter includes an app that opened after it was built.
        if excludedAppGate?.shouldDrop(framePTS: pts, displayBounds: displayBounds) == true { return }
        if PrivateWindowTracker.shared.shouldDrop(framePTS: pts, displayBounds: displayBounds) { return }

        lastEvaluatedPTS = pts

        // Snapshot background-readable settings
        let defaults = UserDefaults.standard
        let fmtRaw = defaults.string(forKey: "settings.storageFormat") ?? SettingsStore.defaultStorageFormat.rawValue
        let fmt = SettingsStore.StorageFormat(rawValue: fmtRaw) ?? SettingsStore.defaultStorageFormat
        let maxEdge = (defaults.object(forKey: "settings.maxLongEdge") != nil) ? defaults.integer(forKey: "settings.maxLongEdge") : SettingsStore.defaultMaxLongEdge
        let quality = (defaults.object(forKey: "settings.lossyQuality") != nil) ? defaults.double(forKey: "settings.lossyQuality") : SettingsStore.defaultLossyQuality
        let dedupEnabled = (defaults.object(forKey: "settings.dedupEnabled") != nil) ? defaults.bool(forKey: "settings.dedupEnabled") : true
        let thr = SettingsStore.storedDedupThreshold(in: defaults)
        let adaptive = (defaults.object(forKey: "settings.adaptiveSampling") != nil) ? defaults.bool(forKey: "settings.adaptiveSampling") : SettingsStore.defaultAdaptiveSampling
        let vaultOn = (defaults.object(forKey: "settings.vaultEnabled") != nil) ? defaults.bool(forKey: "settings.vaultEnabled") : false
        let allowWhileLocked = (defaults.object(forKey: "settings.captureWhileLocked") != nil) ? defaults.bool(forKey: "settings.captureWhileLocked") : true
        let unlockedFlag = VaultKeys.shared.isUnlocked

        // When capture while locked is disabled, avoid hashing or encoding frames.
        // Keep lastHash unchanged so the current screen is captured after unlock.
        if vaultOn && !unlockedFlag && !allowWhileLocked {
            return
        }

        // Resolve app attribution and per-display context once on the output queue.
        let frontTracker = AppActivityTracker.shared
        let frontInfo = frontTracker.current()
        let frontmostPID = frontTracker.currentProcessIdentifier
        let resolvedApp: (bundleId: String?, name: String?)
        let frontContext: String
        if let resolver = displayAppResolver {
            let blacklist = Set((defaults.array(forKey: "settings.blacklistBundleIds") as? [String]) ?? [])
            let resolved = resolver.resolve(for: displayBounds,
                                            frontmost: frontInfo,
                                            frontmostPID: frontmostPID,
                                            blacklistedBundleIds: blacklist)
            resolvedApp = (resolved.bundleId, resolved.name)
            frontContext = Self.displayContextKey(resolved: resolved, frontmostPID: frontmostPID)
        } else {
            resolvedApp = frontInfo
            frontContext = Self.frontContextKey()
        }

        // Compute signatures directly from the pixel buffer before making any CGImage.
        var hashVal: UInt64 = 0
        var grid: LumaGridSignature?
        if dedupEnabled {
            hashVal = hasher.hash64(pixelBuffer: pixelBuffer)
            grid = LumaGridSignature(pixelBuffer: pixelBuffer)
            if skipsAsDuplicate(grid: grid, hash: hashVal, frontContext: frontContext, sensitivity: thr) {
                if fmt == .hevc {
                    handleSkippedHEVCFrame(pixelBuffer, encrypt: vaultOn)
                }
                if adaptive {
                    stableCount += 1
                    currentInterval = min(maxInterval, baseInterval * CFTimeInterval(pow(1.5, Double(stableCount))))
                    reportProbeIntervalIfNeeded()
                }
                return
            }
        }
        if grid == nil, processing == SettingsStore.TextProcessingMode.accessibility.rawValue {
            // Direct mode compares grids to reuse the text of unchanged windows, even without dedup.
            grid = LumaGridSignature(pixelBuffer: pixelBuffer)
        }

        // Retain the pixel buffer to safely use it across queues.
        let retainedPixelBuffer = Unmanaged.passRetained(pixelBuffer)
        handedOff = true
        let differsFromFront = resolvedApp.bundleId != frontInfo.bundleId || resolvedApp.name != frontInfo.name
        let frontAppBundleId: String? = differsFromFront ? (frontInfo.bundleId ?? (frontInfo.name == nil ? "" : nil)) : nil
        let frontAppName: String? = differsFromFront ? frontInfo.name : nil
        let gate = evaluationGate
        workQueue.async { [weak self] in
            defer { gate.signal() }
            guard let self else {
                retainedPixelBuffer.release()
                return
            }
            // Persist directly from the pixel buffer to avoid CGImage creation
            let pb = retainedPixelBuffer.takeUnretainedValue()
            do {
                let tsMs = Int64(Date().timeIntervalSince1970 * 1000)
                let bid = resolvedApp.bundleId
                let name = resolvedApp.name

                let outcome = try self.persist(
                    pixelBuffer: pb,
                    fmt: fmt,
                    tsMs: tsMs,
                    maxEdge: maxEdge,
                    quality: quality,
                    vaultOn: vaultOn,
                    allowWhileLocked: allowWhileLocked,
                    hash64: hashVal,
                    grid: grid,
                    appBundleId: bid,
                    appName: name,
                    frontAppBundleId: frontAppBundleId,
                    frontAppName: frontAppName
                )

                switch outcome {
                case .queuedWhileLocked:
                    // The encrypted snapshot and its metadata are safely queued. Treat it
                    // as an accepted capture so an unchanged locked screen is deduplicated.
                    self.lastHash = hashVal
                    self.lastGrid = grid
                    self.lastFrontContext = frontContext
                    self.stableCount = 0
                    self.currentInterval = self.baseInterval
                    self.lastPersistedPTS = pts
                    self.reportProbeIntervalIfNeeded()
                    retainedPixelBuffer.release()
                    return
                case .skippedWhileLocked:
                    retainedPixelBuffer.release()
                    return
                case let .saved(url, bytes, width, height, thumbPath):
                    let rowId = try Indexer.shared.insertStub(
                        startedAtMs: tsMs,
                        savedURL: url,
                        extra: Indexer.SnapshotExtraMeta(
                            bytes: bytes,
                            width: width,
                            height: height,
                            format: fmt.dbFormatString,
                            hash64: Int64(bitPattern: hashVal)
                        ),
                        appBundleId: bid,
                        appName: name,
                        thumbPath: thumbPath,
                        displayKey: self.displayInfo?.key,
                        frontAppBundleId: frontAppBundleId,
                        frontAppName: frontAppName
                    )

                    if fmt == .hevc {
                        HEVCLiveFrameCache.shared.store(pixelBuffer: pb, path: url, startedAtMs: tsMs)
                    }

                    // Notify UI before OCR to avoid races
                    DispatchQueue.main.async { self.onSnapshot(url, tsMs) }

                    // Reset adaptive state after a real persist
                    self.lastHash = hashVal
                    self.lastGrid = grid
                    self.lastFrontContext = frontContext
                    self.stableCount = 0
                    self.currentInterval = self.baseInterval
                    self.lastPersistedPTS = pts
                    self.reportProbeIntervalIfNeeded()

                    self.processText(snapshotId: rowId, retainedPixelBuffer: retainedPixelBuffer, grid: grid)
                }
            } catch {
                retainedPixelBuffer.release()
                // swallow for now
            }
        }
    }

    /// True if the frame should be skipped as a near-duplicate of the last capture. A skipped frame
    /// with a new frontmost app/window looks the same as the capture, so that context becomes the
    /// baseline; otherwise every later frame would compare with zero tolerance until the next capture.
    func skipsAsDuplicate(grid: LumaGridSignature?, hash: UInt64, frontContext: String?, sensitivity: Int) -> Bool {
        guard isNearDuplicate(grid: grid, hash: hash, frontContext: frontContext, sensitivity: sensitivity) else { return false }
        lastFrontContext = frontContext
        return true
    }

    /// A frame is a near-duplicate if few grid cells changed. A frontmost app/window change drops
    /// the tolerance to zero, so any visible change captures but an identical screen (e.g. a
    /// title-only update) is still skipped. Falls back to the dHash when no grid signature is available.
    func isNearDuplicate(grid: LumaGridSignature?, hash: UInt64, frontContext: String?, sensitivity: Int) -> Bool {
        let contextChanged = lastFrontContext.map { $0 != frontContext } ?? false
        if let grid, let lastGrid {
            let tolerated = contextChanged ? 0 : LumaGridSignature.toleratedChangedCells(forSensitivity: sensitivity)
            return grid.changedCells(comparedTo: lastGrid) <= tolerated
        }
        guard let lastHash else { return false }
        return ImageHasher.hamming(lastHash, hash) <= (contextChanged ? 0 : sensitivity)
    }

    static func displayContextKey(resolved: DisplayAppResolver.ResolvedDisplayApp,
                                  frontmostPID: pid_t,
                                  titleProvider: (pid_t) -> String? = FrontWindowTitleReader.title(forProcess:)) -> String {
        let bundleId = resolved.bundleId ?? ""
        if resolved.isFrontmost {
            let title = titleProvider(frontmostPID) ?? ""
            return bundleId + "\u{1F}" + title
        }
        return bundleId + "\u{1F}#\(resolved.windowID)"
    }

    static func frontContextKey() -> String {
        let tracker = AppActivityTracker.shared
        let bundleId = tracker.current().bundleId ?? ""
        let title = FrontWindowTitleReader.title(forProcess: tracker.currentProcessIdentifier) ?? ""
        return bundleId + "\u{1F}" + title
    }

    /// Lets in-flight capture and OCR work finish, but waits at most `timeout`. A Vision OCR call
    /// that never returns would otherwise block quitting and capture restarts (e.g. on wake) forever.
    func shutdown(timeout: TimeInterval = 2.0) {
        let drained = DispatchSemaphore(value: 0)
        workQueue.async { [ocrQueue] in
            ocrQueue.async { drained.signal() }
        }
        if drained.wait(timeout: .now() + timeout) == .timedOut {
            fputs("[Capture] Shutdown timed out waiting for capture/OCR work; continuing.\n", stderr)
        }
        hevcStore.shutdown()
    }
}
