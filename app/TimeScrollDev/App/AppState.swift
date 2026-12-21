import Foundation
import Combine

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var isCapturing: Bool = false
    @Published private(set) var isCaptureStarting: Bool = false
    @Published private(set) var screenCaptureStatus: CaptureSourceStatus = .inactive
    @Published private(set) var microphoneCaptureStatus: CaptureSourceStatus = .inactive
    @Published private(set) var systemAudioCaptureStatus: CaptureSourceStatus = .inactive
    @Published var lastSnapshotURL: URL?
    // Always increments for every snapshot row inserted so SwiftUI can react
    @Published var lastSnapshotTick: Int = 0

    let snapshotStore = SnapshotStore.shared

    lazy var captureManager: CaptureManager = {
        let manager = CaptureManager { [weak self] url, takenAtMs in
            Task { @MainActor in
                TimeWarpRecorder.shared.snapshotCaptured(atMs: takenAtMs)
                if !VaultManager.shared.isVaultEnabled || VaultManager.shared.isUnlocked {
                    self?.lastSnapshotURL = url
                    self?.lastSnapshotTick &+= 1
                }
            }
        }
        return manager
    }()

    let audioCaptureController = AudioCaptureController()
    private var audioPausedForVault = false
    private var captureLifecycleGeneration = 0
    private var captureTransitionInProgress = false
    private var captureStopInProgress = false
    // Failed sources can stop running while the user still wants capture to resume.
    private var captureRequested = false
    private var streamRecoveryTask: Task<Void, Never>?
    private var displayChangeTask: Task<Void, Never>?
    private var screenSaverActive = false
    private var screenSaverPauseInProgress = false

    func startCaptureIfNeeded() async {
        if isCapturing || isCaptureStarting || captureTransitionInProgress { return }
        // Recording into a folder the data has half left would split it further.
        if StorageMoveRecovery.isBlocking {
            screenCaptureStatus = .failed("Finish moving your data to its new folder first, in Settings ▸ Storage.")
            return
        }
        captureLifecycleGeneration &+= 1
        let generation = captureLifecycleGeneration
        captureTransitionInProgress = true
        isCaptureStarting = true
        defer {
            if captureLifecycleGeneration == generation {
                captureTransitionInProgress = false
                isCaptureStarting = false
            }
        }

        let selection = CaptureModeSelection(defaults: .standard)
        guard selection.hasAnyCaptureEnabled else { return }
        captureRequested = true

        let screenPermissionGranted: Bool
        if !selection.requiresScreenRecordingPermission || Permissions.isScreenRecordingGranted() {
            screenPermissionGranted = true
        } else {
            screenPermissionGranted = await Permissions.requestScreenRecording()
        }
        guard captureLifecycleGeneration == generation else { return }
        let microphonePermissionGranted: Bool
        if !selection.requiresMicrophonePermission || Permissions.isMicrophoneGranted() {
            microphonePermissionGranted = true
        } else {
            microphonePermissionGranted = await Permissions.requestMicrophone()
        }
        guard captureLifecycleGeneration == generation else { return }

        var startedScreen = false
        var startedAudio = false
        var screenPausedForScreenSaver = false

        if selection.capturesScreen {
            if screenPermissionGranted, screenSaverActive {
                screenPausedForScreenSaver = true
                screenCaptureStatus = .pausedForScreenSaver
            } else if screenPermissionGranted {
                screenCaptureStatus = .starting
                do {
                    try await captureManager.start()
                    guard captureLifecycleGeneration == generation else {
                        await captureManager.stop()
                        return
                    }
                    startedScreen = true
                    screenCaptureStatus = .running
                } catch {
                    guard captureLifecycleGeneration == generation else { return }
                    fputs("[Capture] Failed to start screen capture: \(error.localizedDescription)\n", stderr)
                    screenCaptureStatus = .failed(error.localizedDescription)
                }
            } else {
                screenCaptureStatus = .failed("Screen Recording permission is required.")
            }
        } else {
            screenCaptureStatus = .inactive
        }

        if selection.capturesAudio {
            if VaultManager.shared.isVaultEnabled && !VaultManager.shared.isUnlocked {
                audioPausedForVault = true
                microphoneCaptureStatus = selection.capturesMicrophone ? .pausedForVault : .inactive
                systemAudioCaptureStatus = selection.capturesSystemAudio ? .pausedForVault : .inactive
            } else {
                audioPausedForVault = false
                await AudioSegmentProcessor.shared.resumePendingWork()
                microphoneCaptureStatus = selection.capturesMicrophone ? .starting : .inactive
                systemAudioCaptureStatus = selection.capturesSystemAudio ? .starting : .inactive
                let result = await audioCaptureController.start(
                    captureMicrophone: selection.capturesMicrophone && microphonePermissionGranted,
                    captureSystemAudio: selection.capturesSystemAudio && screenPermissionGranted
                )
                guard captureLifecycleGeneration == generation else {
                    await audioCaptureController.stop(drainProcessing: false)
                    return
                }
                startedAudio = result.startedAny
                microphoneCaptureStatus = sourceStatus(requested: selection.capturesMicrophone,
                                                       permissionGranted: microphonePermissionGranted,
                                                       started: result.microphoneStarted,
                                                       error: result.microphoneError,
                                                       permissionName: "Microphone")
                systemAudioCaptureStatus = sourceStatus(requested: selection.capturesSystemAudio,
                                                        permissionGranted: screenPermissionGranted,
                                                        started: result.systemAudioStarted,
                                                        error: result.systemAudioError,
                                                        permissionName: "Screen Recording")
            }
        } else {
            microphoneCaptureStatus = .inactive
            systemAudioCaptureStatus = .inactive
        }

        isCapturing = startedScreen || startedAudio || audioPausedForVault || screenPausedForScreenSaver
        TimeWarpRecorder.shared.setCaptureRunning(startedScreen)
        if isCapturing {
            UsageTracker.shared.captureStarted()
        }
        // The screensaver may have started or ended while the screen was starting.
        reconcileScreenSaverPause()
    }

    func stopCaptureIfNeeded() async {
        captureRequested = false
        streamRecoveryTask?.cancel()
        displayChangeTask?.cancel()
        await stopCapture()
    }

    private func stopCapture() async {
        guard !captureStopInProgress else { return }
        captureStopInProgress = true
        defer { captureStopInProgress = false }
        captureLifecycleGeneration &+= 1
        captureTransitionInProgress = true
        isCaptureStarting = false
        TimeWarpRecorder.shared.setCaptureRunning(false)
        await captureManager.stop()
        AXManualAccessibilityLeases.shared.releaseAllInBackground()
        await audioCaptureController.stop(drainProcessing: false)
        isCapturing = false
        audioPausedForVault = false
        screenCaptureStatus = .inactive
        microphoneCaptureStatus = .inactive
        systemAudioCaptureStatus = .inactive
        UsageTracker.shared.captureStopped()
        captureTransitionInProgress = false
    }

    /// ScreenCaptureKit ended a stream, for example on display sleep, a replayd crash,
    /// or Stop in the system's screen-recording menu.
    func screenStreamDidStop(userStopped: Bool) {
        guard isCapturing, !captureStopInProgress, screenCaptureStatus != .pausedForScreenSaver else { return }
        if userStopped {
            captureRequested = false
            streamRecoveryTask?.cancel()
            Task { await stopCaptureIfNeeded() }
            return
        }
        guard streamRecoveryTask == nil else { return }
        streamRecoveryTask = Task {
            defer { streamRecoveryTask = nil }
            // launchd relaunches replayd, but that takes a few seconds.
            for delay: UInt64 in [3, 10, 30, 60, 120] {
                let generation = captureLifecycleGeneration
                do {
                    try await Task.sleep(nanoseconds: delay * 1_000_000_000)
                } catch { return }
                // Capture was stopped or restarted elsewhere in the meantime.
                guard !Task.isCancelled, captureRequested, captureLifecycleGeneration == generation else { return }
                await restartCaptureIfRunning()
                if screenCaptureStatus.isRunning || screenCaptureStatus == .pausedForScreenSaver { return }
            }
        }
    }

    /// Displays changed or woke. Restart for a changed display set, or retry a source
    /// that could not start while displays were asleep or still reconnecting.
    func displaysDidChange() {
        displayChangeTask?.cancel()
        guard captureRequested, CaptureModeSelection(defaults: .standard).capturesScreen else { return }
        displayChangeTask = Task {
            // Displays, and ScreenCaptureKit's view of them, take a few seconds to settle.
            for delay: UInt64 in [3, 10, 30] {
                let generation = captureLifecycleGeneration
                do {
                    try await Task.sleep(nanoseconds: delay * 1_000_000_000)
                } catch { return }
                guard !Task.isCancelled, captureRequested, captureLifecycleGeneration == generation else { return }
                // Resuming after the screensaver starts the streams from the displays present then.
                if screenCaptureStatus == .pausedForScreenSaver { return }
                if screenCaptureStatus.isRunning {
                    guard await captureManager.displaysChangedSinceStart() else { return }
                }
                guard !Task.isCancelled, captureRequested, captureLifecycleGeneration == generation else { return }
                await restartCaptureIfRunning()
            }
        }
    }

    func restartCaptureIfRunning() async {
        guard captureRequested, !captureTransitionInProgress else { return }
        await stopCapture()
        guard captureRequested else { return }
        await startCaptureIfNeeded()
    }

    // MARK: - Screensaver

    /// Screen capture stops while a screensaver shows and starts again when it ends; audio keeps recording.
    func screenSaverDidChange(isActive: Bool) {
        screenSaverActive = isActive
        reconcileScreenSaverPause()
    }

    /// Brings the screen source in line with the screensaver state. One pass runs at a time and
    /// repeats until nothing is left to do, so a change that arrives meanwhile is not lost.
    private func reconcileScreenSaverPause() {
        guard !screenSaverPauseInProgress else { return }
        screenSaverPauseInProgress = true
        Task {
            defer { screenSaverPauseInProgress = false }
            while await applyScreenSaverPauseOnce() {}
        }
    }

    private func applyScreenSaverPauseOnce() async -> Bool {
        // A start or stop in flight reads the screensaver state itself, and a start reconciles when it ends.
        guard captureRequested, !captureTransitionInProgress, !captureStopInProgress else { return false }
        switch ScreenSaverPausePlan.action(screenSaverActive: screenSaverActive, screenStatus: screenCaptureStatus) {
        case .none:
            return false
        case .pause:
            await pauseScreenForScreenSaver()
        case .resume:
            await resumeScreenAfterScreenSaver()
        }
        return true
    }

    private func pauseScreenForScreenSaver() async {
        // A new generation also ends pending stream-recovery and display-change retries.
        captureLifecycleGeneration &+= 1
        let generation = captureLifecycleGeneration
        captureTransitionInProgress = true
        screenCaptureStatus = .pausedForScreenSaver
        TimeWarpRecorder.shared.setCaptureRunning(false)
        await captureManager.stop()
        AXManualAccessibilityLeases.shared.releaseAllInBackground()
        if captureLifecycleGeneration == generation {
            captureTransitionInProgress = false
        }
    }

    private func resumeScreenAfterScreenSaver() async {
        captureLifecycleGeneration &+= 1
        let generation = captureLifecycleGeneration
        captureTransitionInProgress = true
        defer {
            if captureLifecycleGeneration == generation {
                captureTransitionInProgress = false
            }
        }
        screenCaptureStatus = .starting
        do {
            try await captureManager.start()
            guard captureLifecycleGeneration == generation else {
                await captureManager.stop()
                return
            }
            screenCaptureStatus = .running
            TimeWarpRecorder.shared.setCaptureRunning(true)
        } catch {
            guard captureLifecycleGeneration == generation else { return }
            fputs("[Capture] Failed to resume screen capture after the screensaver: \(error.localizedDescription)\n", stderr)
            screenCaptureStatus = .failed(error.localizedDescription)
            // Retries with the same backoff as a stream that stopped on its own.
            screenStreamDidStop(userStopped: false)
        }
    }

    func retryNewlyAuthorizedSourcesIfNeeded() async {
        guard isCapturing else { return }
        let selection = CaptureModeSelection(defaults: .standard)
        let requestedModel = UserDefaults.standard.string(forKey: "settings.whisperModelID")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let modelID = requestedModel?.isEmpty == false ? requestedModel! : SettingsStore.defaultWhisperModelID
        let audioModelReady = WhisperModelStore.isModelAvailable(modelID)
        let microphoneBecameAvailable = selection.capturesMicrophone
            && !microphoneCaptureStatus.isRunning
            && Permissions.isMicrophoneGranted()
            && audioModelReady
        let systemAudioBecameAvailable = selection.capturesSystemAudio
            && !systemAudioCaptureStatus.isRunning
            && Permissions.isScreenRecordingGranted()
            && audioModelReady
        let screenBecameAvailable = selection.capturesScreen
            && !screenCaptureStatus.isRunning
            && screenCaptureStatus != .pausedForScreenSaver
            && Permissions.isScreenRecordingGranted()
        if microphoneBecameAvailable || systemAudioBecameAvailable || screenBecameAvailable {
            await restartCaptureIfRunning()
        }
    }

    func pauseAudioForVaultLock() async {
        let selection = CaptureModeSelection(defaults: .standard)
        let shouldResumeAudio = isCapturing && selection.capturesAudio
        await audioCaptureController.stop(drainProcessing: false)
        await AudioSegmentProcessor.shared.pauseForVaultLock()
        audioPausedForVault = shouldResumeAudio
        microphoneCaptureStatus = shouldResumeAudio && selection.capturesMicrophone ? .pausedForVault : .inactive
        systemAudioCaptureStatus = shouldResumeAudio && selection.capturesSystemAudio ? .pausedForVault : .inactive
    }

    func resumeAudioAfterVaultUnlockIfNeeded() async {
        guard isCapturing, audioPausedForVault else {
            audioPausedForVault = false
            await AudioSegmentProcessor.shared.resumePendingWork()
            return
        }
        audioPausedForVault = false
        let selection = CaptureModeSelection(defaults: .standard)
        let result = await audioCaptureController.start()
        microphoneCaptureStatus = sourceStatus(requested: selection.capturesMicrophone,
                                               permissionGranted: Permissions.isMicrophoneGranted(),
                                               started: result.microphoneStarted,
                                               error: result.microphoneError,
                                               permissionName: "Microphone")
        systemAudioCaptureStatus = sourceStatus(requested: selection.capturesSystemAudio,
                                                permissionGranted: Permissions.isScreenRecordingGranted(),
                                                started: result.systemAudioStarted,
                                                error: result.systemAudioError,
                                                permissionName: "Screen Recording")
    }

    func shutdown() async {
        captureRequested = false
        streamRecoveryTask?.cancel()
        displayChangeTask?.cancel()
        captureLifecycleGeneration &+= 1
        captureTransitionInProgress = true
        isCaptureStarting = false
        await TimeWarpRecorder.shared.stopForShutdown()
        await captureManager.stop()
        await audioCaptureController.stop(drainProcessing: false)
        let drained = await AudioSegmentProcessor.shared.drain(timeoutNanoseconds: 10_000_000_000)
        if !drained {
            fputs("[Audio] Shutdown timed out while transcribing; pending work will resume on next launch.\n", stderr)
        }
        isCapturing = false
        captureTransitionInProgress = false
    }

    private func sourceStatus(requested: Bool,
                              permissionGranted: Bool,
                              started: Bool,
                              error: String?,
                              permissionName: String) -> CaptureSourceStatus {
        guard requested else { return .inactive }
        guard permissionGranted else { return .failed("\(permissionName) permission is required.") }
        if started { return .running }
        return .failed(error ?? "The capture source could not start.")
    }
}
