import Foundation
import ScreenCaptureKit
import CoreMedia

final class CaptureManager: NSObject {
    private var streams: [SCStream] = []
    private var streamConfigurations: [SCStreamConfiguration] = []
    private var configuredProbeIntervals: [Double] = []
    private var outputs: [FrameOutput] = []
    private var capturedDisplays: [SCDisplay] = []
    /// Every display ScreenCaptureKit offered when capture started, with its bounds and resolution.
    /// Compares ScreenCaptureKit with itself, so hot-plugs, resizes, and arrangement changes trigger a restart.
    private var availableDisplaySignatures: Set<DisplayIdentity.Signature> = []
    private var mainDisplayIDAtStart: CGDirectDisplayID = 0
    private let outputQueue = DispatchQueue(label: "TimeScroll.Capture.Output")
    private let streamDelegate = StreamDelegate()
    private var appSwitchObserver: AppSwitchObserver?
    private var excludedAppObserver: ExcludedAppObserver?
    private lazy var excludedAppGate = ExcludedAppGate { [weak self] in
        Task { @MainActor [weak self] in
            await self?.refreshExclusions()
        }
    }
    private var appliedExcludedPIDs: Set<pid_t> = []
    private var appliedPrivateWindowPlan = PrivateWindowFilterPlan.empty
    private var privateBrowserObserver: PrivateBrowserObserver?
    private var isRefreshingExclusions = false
    private var needsAnotherExclusionRefresh = false
    private let onSnapshot: (URL, Int64) -> Void

    init(onSnapshot: @escaping (URL, Int64) -> Void) {
        self.onSnapshot = onSnapshot
        super.init()
    }

    /// Starts one stream per display. All or nothing: if any stream fails to start, those already
    /// running are stopped, so capture never continues while the app reports it as off.
    func start() async throws {
        do {
            try await startStreams()
        } catch {
            await stop()
            throw error
        }
    }

    private func startStreams() async throws {
        let content = try await shareableContent()

        // Determine which displays to capture based on settings (background-safe via UserDefaults)
        let d = UserDefaults.standard
        let mode = SettingsStore.DisplayCaptureMode(rawValue: d.string(forKey: "settings.captureDisplayMode") ?? "") ?? SettingsStore.defaultDisplayCaptureMode
        // "Main" is the display with the menu bar; SCShareableContent's order is arbitrary.
        let mainDisplay = content.displays.first { $0.displayID == CGMainDisplayID() } ?? content.displays.first
        let displays: [SCDisplay] = mode == .first ? (mainDisplay.map { [$0] } ?? []) : content.displays
        let displayTracker = displays.count > 1 ? ActiveDisplayTracker(displayIDs: displays.map(\.displayID)) : nil
        let activeDisplay = mode == .active ? displayTracker : nil
        guard !displays.isEmpty else { throw NSError(domain: "TS", code: -2) }
        let screenNames = await DisplayIdentity.currentScreenNames()
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let displayInfos: [DisplayInfo] = displays.enumerated().map { index, display in
            DisplayIdentity.displayInfo(for: display, screenNames: screenNames, fallbackIndex: index + 1, nowMs: nowMs)
        }
        let vaultOnAtStart = (d.object(forKey: "settings.vaultEnabled") != nil) ? d.bool(forKey: "settings.vaultEnabled") : false
        if !vaultOnAtStart || VaultKeys.shared.isUnlocked {
            DispatchQueue.global(qos: .utility).async {
                for info in displayInfos {
                    try? DB.shared.upsertDisplay(info)
                }
                // History from before displays had durable keys joins the display it came from.
                DB.shared.adoptLegacyDisplayKeys(for: displayInfos)
            }
        }
        let displayAppResolver: DisplayAppResolver? = (mode == .all && displays.count > 1) ? DisplayAppResolver() : nil
        let baseCaptureInterval = {
            let value = d.double(forKey: "settings.captureMinInterval")
            return value > 0 ? value : SettingsStore.defaultCaptureMinInterval
        }()
        let initialProbeInterval = Self.probeInterval(forCaptureInterval: baseCaptureInterval)

        // Capture scale is user-configurable; default 0.8
        let capScale = (d.object(forKey: "settings.captureScale") != nil) ? d.double(forKey: "settings.captureScale") : SettingsStore.defaultCaptureScale
        let scale = max(0.5, min(capScale, 1.0))

        // Configure and start a stream per display
        var newStreams: [SCStream] = []
        var newConfigs: [SCStreamConfiguration] = []
        var newProbeIntervals: [Double] = []
        var newOutputs: [FrameOutput] = []
        // Compute initial exclusion set once and reuse per display
        let blacklistBundleSet = Set((UserDefaults.standard.array(forKey: "settings.blacklistBundleIds") as? [String]) ?? [])
        let blacklistApps: [SCRunningApplication] = excludedApplications(bundleIds: blacklistBundleSet, content: content)
        appliedExcludedPIDs = Set(blacklistApps.map(\.processID))
        excludedAppGate.updateCovered(appliedExcludedPIDs,
                                      running: ExcludedAppObserver.runningPIDs(bundleIds: blacklistBundleSet),
                                      at: .zero)
        excludedAppObserver?.invalidate()
        excludedAppObserver = ExcludedAppObserver { [excludedAppGate] in
            excludedAppGate.updateRunning(ExcludedAppObserver.runningPIDs(bundleIds: ExcludedAppObserver.storedBundleIds()))
        }
        appliedPrivateWindowPlan = .empty
        PrivateWindowTracker.shared.reset()
        PrivateWindowTracker.shared.setFilterStaleHandler { [weak self] in
            Task { @MainActor [weak self] in
                await self?.refreshExclusions()
            }
        }
        PrivateWindowTracker.shared.updateBrowsers(PrivateBrowserObserver.runningBrowsers(excluding: blacklistBundleSet))
        privateBrowserObserver?.invalidate()
        privateBrowserObserver = PrivateBrowserObserver {
            PrivateWindowTracker.shared.updateBrowsers(
                PrivateBrowserObserver.runningBrowsers(excluding: ExcludedAppObserver.storedBundleIds()))
        }

        for (displayIndex, display) in displays.enumerated() {
            let streamIndex = newStreams.count
            let displayInfo = displayInfos[displayIndex]
            let cfg = SCStreamConfiguration()
            cfg.queueDepth = 8
            // NV12 saves bandwidth; if you see issues in your stack, switch back to BGRA.
            cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            cfg.showsCursor = false
            cfg.colorSpaceName = CGColorSpace.sRGB
            cfg.minimumFrameInterval = CMTime(seconds: initialProbeInterval, preferredTimescale: 600)

            // Downscale at the source to cut energy cost
            let w = Int(Double(display.width) * scale)
            let h = Int(Double(display.height) * scale)
            cfg.width = max(640, w)
            cfg.height = max(360, h)
            cfg.scalesToFit = true

            // Build a content filter that excludes any blacklisted applications
            let filter = filterFor(display: display, apps: blacklistApps)
            let stream = SCStream(filter: filter, configuration: cfg, delegate: streamDelegate)
            let output = FrameOutput(
                onSnapshot: onSnapshot,
                hevcStore: HEVCVideoStore(namespace: String(display.displayID)),
                displayBounds: CGDisplayBounds(display.displayID),
                displayInfo: displayInfo,
                displayAppResolver: displayAppResolver,
                isActiveDisplay: activeDisplay.map { tracker in { tracker.isActive(display.displayID) } },
                excludedAppGate: excludedAppGate,
                onProbeIntervalChanged: { [weak self] probeInterval in
                    self?.scheduleProbeIntervalUpdate(probeInterval, for: streamIndex)
                }
            )
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: outputQueue)
            newStreams.append(stream)
            newConfigs.append(cfg)
            newProbeIntervals.append(initialProbeInterval)
            newOutputs.append(output)
        }

        // Assign to properties so they are retained during start
        streams = newStreams
        streamConfigurations = newConfigs
        configuredProbeIntervals = newProbeIntervals
        outputs = newOutputs
        capturedDisplays = displays
        availableDisplaySignatures = Set(content.displays.map(DisplayIdentity.Signature.init(display:)))
        mainDisplayIDAtStart = CGMainDisplayID()
        appSwitchObserver?.invalidate()
        // Outputs and displayTracker are only touched on outputQueue, where their sample handlers also run.
        nonisolated(unsafe) let switchTargets: [(displayID: CGDirectDisplayID, output: FrameOutput)] = zip(displays, newOutputs).map {
            ($0.displayID, $1)
        }
        nonisolated(unsafe) let switchDisplayTracker = displayTracker
        let scopeSwitchToActiveDisplay = (mode == .all && switchTargets.count > 1)
        appSwitchObserver = AppSwitchObserver { [outputQueue] activatedPID in
            outputQueue.async {
                if scopeSwitchToActiveDisplay,
                   let tracker = switchDisplayTracker,
                   let activeID = tracker.activeDisplayID(forPID: activatedPID, forceRefresh: true),
                   let match = switchTargets.first(where: { $0.displayID == activeID }) {
                    match.output.noteAppSwitch()
                    return
                }
                for target in switchTargets { target.output.noteAppSwitch() }
            }
        }
        for stream in streams {
            try await stream.startCapture()
        }
        DisplayTopologyTracker.shared.captureStarted(displayKeys: displayInfos.map(\.key), atMs: nowMs)
    }

    func stop() async {
        DisplayTopologyTracker.shared.captureStopped()
        appSwitchObserver?.invalidate()
        appSwitchObserver = nil
        excludedAppObserver?.invalidate()
        excludedAppObserver = nil
        privateBrowserObserver?.invalidate()
        privateBrowserObserver = nil
        for stream in streams {
            try? await stream.stopCapture()
        }
        excludedAppGate.reset()
        PrivateWindowTracker.shared.setFilterStaleHandler(nil)
        PrivateWindowTracker.shared.reset()
        appliedPrivateWindowPlan = .empty
        flushWriters()
        streams.removeAll()
        streamConfigurations.removeAll()
        configuredProbeIntervals.removeAll()
        outputs.removeAll()
        capturedDisplays.removeAll()
        availableDisplaySignatures.removeAll()
        mainDisplayIDAtStart = 0
    }

    /// Whether ScreenCaptureKit now offers a different set, arrangement, or resolution of displays,
    /// or the menu-bar display moved, compared to when capture started.
    func displaysChangedSinceStart() async -> Bool {
        guard !availableDisplaySignatures.isEmpty,
              let content = try? await shareableContent() else { return false }
        let current = Set(content.displays.map(DisplayIdentity.Signature.init(display:)))
        return current != availableDisplaySignatures || CGMainDisplayID() != mainDisplayIDAtStart
    }

    /// Best-effort fallback for process termination after normal shutdown was skipped.
    func flushWriters() {
        for output in outputs {
            output.shutdown()
        }
    }

    private static func probeInterval(forCaptureInterval interval: Double) -> Double {
        min(5.0, max(0.5, interval / 2.0))
    }

    private func scheduleProbeIntervalUpdate(_ seconds: Double, for index: Int) {
        Task { @MainActor [weak self] in
            await self?.applyProbeIntervalUpdate(seconds, for: index)
        }
    }

    @MainActor
    private func applyProbeIntervalUpdate(_ seconds: Double, for index: Int) async {
        guard streams.indices.contains(index), streamConfigurations.indices.contains(index), configuredProbeIntervals.indices.contains(index) else {
            return
        }
        let clamped = min(5.0, max(0.5, seconds))
        let current = configuredProbeIntervals[index]
        if abs(current - clamped) < 0.25 {
            return
        }
        let config = streamConfigurations[index]
        config.minimumFrameInterval = CMTime(seconds: clamped, preferredTimescale: 600)
        do {
            try await streams[index].updateConfiguration(config)
            configuredProbeIntervals[index] = clamped
        } catch {
            // Ignore transient configuration update failures; the stream keeps running.
        }
    }

    // MARK: - Helpers (DRY)
    /// Includes off-screen windows: an on-screen-only list omits excluded apps that are hidden or on
    /// another Space, and they would then be captured once they appear.
    private func shareableContent() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    }

    private func excludedApplications(bundleIds: Set<String>, content: SCShareableContent) -> [SCRunningApplication] {
        guard !bundleIds.isEmpty else { return [] }
        return content.applications.filter { bundleIds.contains($0.bundleIdentifier) }
    }

    private func filterFor(display: SCDisplay, apps: [SCRunningApplication], exceptingWindows: [SCWindow] = []) -> SCContentFilter {
        SCContentFilter(display: display, excludingApplications: apps, exceptingWindows: exceptingWindows)
    }

    /// Rebuilds the stream filters from the stored list. Concurrent calls coalesce, and the last
    /// pass always sees the latest list.
    @MainActor
    func refreshExclusions() async {
        TimeWarpRecorder.shared.exclusionsChanged()
        guard !streams.isEmpty else { return }
        if isRefreshingExclusions {
            needsAnotherExclusionRefresh = true
            return
        }
        isRefreshingExclusions = true
        defer { isRefreshingExclusions = false }
        repeat {
            needsAnotherExclusionRefresh = false
            await refreshExclusionsOnce()
        } while needsAnotherExclusionRefresh
    }

    @MainActor
    private func refreshExclusionsOnce() async {
        let bundleIds = ExcludedAppObserver.storedBundleIds()
        let running = ExcludedAppObserver.runningPIDs(bundleIds: bundleIds)
        do {
            let content = try await shareableContent()
            let apps = excludedApplications(bundleIds: bundleIds, content: content)
            let pids = Set(apps.map(\.processID))
            let tracker = PrivateWindowTracker.shared
            tracker.updateBrowsers(PrivateBrowserObserver.runningBrowsers(excluding: bundleIds))
            tracker.retain(existing: Set(content.windows.map(\.windowID)))
            let plan = tracker.filterPlan(listedPIDs: Set(content.applications.map(\.processID)))
            // The filter stays as it was if a stream refuses the update, so frames keep being checked.
            if pids != appliedExcludedPIDs || plan != appliedPrivateWindowPlan {
                let browsers = content.applications.filter { plan.browserPIDs.contains($0.processID) && !pids.contains($0.processID) }
                let excepted = content.windows.filter { plan.exceptedWindowIDs.contains($0.windowID) }
                guard await applyExclusions(apps: apps + browsers, exceptingWindows: excepted) else { return }
                appliedExcludedPIDs = pids
                appliedPrivateWindowPlan = plan
            }
            let appliedAt = CMClockGetTime(CMClockGetHostTimeClock())
            tracker.filterApplied(plan, at: appliedAt)
            excludedAppGate.updateCovered(pids, running: running, at: appliedAt)
        } catch {
            excludedAppGate.updateRunning(running)
        }
    }

    @MainActor
    private func applyExclusions(apps: [SCRunningApplication], exceptingWindows: [SCWindow]) async -> Bool {
        var succeeded = true
        for (index, stream) in streams.enumerated() {
            guard capturedDisplays.indices.contains(index) else { continue }
            let display = capturedDisplays[index]
            let filter = filterFor(display: display, apps: apps, exceptingWindows: exceptingWindows)
            do {
                try await stream.updateContentFilter(filter)
            } catch {
                succeeded = false
            }
        }
        return succeeded
    }
}

final class StreamDelegate: NSObject, SCStreamDelegate {
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        #if DEBUG
        print("SCStream stopped with error:", error)
        #endif
        // Without this the app keeps showing itself as recording after replayd crashes.
        let userStopped = (error as? SCStreamError)?.code == .userStopped
        Task { @MainActor in
            AppState.shared.screenStreamDidStop(userStopped: userStopped)
        }
    }
}
