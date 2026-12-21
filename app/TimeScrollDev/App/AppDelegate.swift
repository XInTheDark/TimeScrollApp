import Foundation
import AppKit
import Combine
#if canImport(Sparkle)
import Sparkle
#endif

// Windows: helper to ignore the status bar host window when deciding whether
// the app currently has a user-facing window. The status item always keeps an
// NSStatusBarWindow alive and visible, which would otherwise prevent us from
// hiding the Dock icon.
extension NSApplication {
    var ts_hasVisibleUserWindow: Bool {
        let statusBarWindowClass: AnyClass? = NSClassFromString("NSStatusBarWindow")
        return windows.contains { window in
            guard window.isVisible else { return false }
            // Exclude the system status bar host window and any other status-bar-level windows
            if let cls = statusBarWindowClass, window.isKind(of: cls) { return false }
            if window.level == .statusBar { return false }
            return true
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem?
    var prefsWC: NSWindowController?
    var mainWC: NSWindowController?
    var onboardingWC: NSWindowController?
    var summarySetupWC: NSWindowController?
    var updateNotiTokens: [NSObjectProtocol] = []
    var powerNotiTokens: [NSObjectProtocol] = []
    var captureStateCancellables: Set<AnyCancellable> = []
    var lastWakeRestartAt: TimeInterval = 0
    var screenSaverObserver: ScreenSaverObserver?
    var terminationPreparationStarted = false
    #if canImport(Sparkle)
    var updaterController: SPUStandardUpdaterController!
    var updatesDelegate: UpdatesDelegate!
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !TestHostEnvironment.isRunningUnitTests else { return }
        print("[App] applicationDidFinishLaunching")
        _ = UsageTracker.shared // Records the launch time before capture can write a snapshot.
        _ = DisplayTopologyTracker.shared
        let bundleId = Bundle.main.bundleIdentifier ?? "(nil)"
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?.path ?? "(unknown)"
        print("[Prefs] Launch bundle=\(bundleId) libraryDir=\(lib)")
        // Seed App Group defaults so the MCP helper can see storage bookmarks/paths immediately
        StoragePaths.syncSharedDefaultsFromStandard()
        setupStatusItem()
        TimeWarpPointController.shared.start()
        installStatusItemObservers()

        // Sparkle updater (if available)
        #if canImport(Sparkle)
        updatesDelegate = UpdatesDelegate()
        updaterController = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: updatesDelegate,
            userDriverDelegate: nil
        )
        print("[Sparkle] SPUStandardUpdaterController initialized")
        applySparklePrefsFromSettings()
        // Optional: initial background check shortly after launch
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self else { return }
            if SettingsStore.sharedEnableAutoCheckUpdatesSnapshot() {
                updaterController.updater.checkForUpdatesInBackground()
                print("[Sparkle] Scheduled initial background update check")
            }
        }
        #endif

        // Apply start-minimized and dock visibility policy
        DispatchQueue.main.async { [weak self] in
            #if DEBUG
            if DemoMode.isActive {
                DemoDirector.shared.start(showMainWindow: { self?.showMainWindow() })
                return
            }
            #endif
            // Load vault prefs
            VaultManager.shared.loadPrefs()
            self?.applyStartMinimizedIfNeeded()
            self?.updateActivationPolicy()
            self?.installSettingsObservers()
            self?.installWindowObservers()
            self?.installUpdateNotificationObservers()
            self?.installSleepWakeObservers()
            self?.installScreenSaverObserver()
            MCPBridgeServer.shared.start()
            // A storage move the last run did not survive left the data in two folders. Nothing
            // that reads or writes it starts until that is settled.
            if StorageMoveRecovery.isBlocking {
                StorageMoveRecoveryPrompt.shared.whenResolved = { [weak self] in self?.startUsingStorage() }
                StorageMoveRecoveryPrompt.shared.present()
            } else {
                self?.startUsingStorage()
            }
        }
    }

    /// The part of launch that needs the storage folder: maintenance, setup, capture and the vault.
    private func startUsingStorage() {
        StorageMaintenanceManager.shared.start()
        BackgroundSummaryRunner.shared.start()
        // Show onboarding when the currently configured capture/text modes still need permissions,
        // or when setup relaunched to pick up newly granted ones.
        let captureSelection = CaptureModeSelection(settings: SettingsStore.shared)
        let hasRequiredPermissions = Permissions.hasRequiredCapturePermissions(
            for: captureSelection,
            textProcessingMode: SettingsStore.shared.textProcessingMode
        )
        if !hasRequiredPermissions || OnboardingResume.isPending() {
            showOnboardingWindow()
        } else {
            applyAutoStartCaptureIfNeeded()
            showSummarySetupIfNeeded()
        }
        // Prompt unlock if vault is enabled
        if SettingsStore.shared.vaultEnabled {
            Task { await VaultManager.shared.unlock(presentingWindow: NSApp.keyWindow) }
        } else {
            Task { await AudioSegmentProcessor.shared.resumePendingWork() }
        }
        // A link that launched the app has waited for the window and vault state.
        Task { await DeepLinkHandler.shared.appBecameReady() }
    }

    deinit {
        for token in updateNotiTokens { NotificationCenter.default.removeObserver(token) }
        updateNotiTokens.removeAll()
        for token in powerNotiTokens { NotificationCenter.default.removeObserver(token) }
        powerNotiTokens.removeAll()
        captureStateCancellables.removeAll()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !TestHostEnvironment.isRunningUnitTests else { return .terminateNow }
        guard !terminationPreparationStarted else { return .terminateLater }
        terminationPreparationStarted = true
        Task { @MainActor in
            // A storage move in progress finishes first; exiting mid-move would split the data.
            await StorageMigrationManager.shared.waitUntilIdle()
            await AppState.shared.shutdown()
            if SettingsStore.shared.vaultEnabled {
                await VaultManager.shared.lockAfterCaptureStoppedForTermination()
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // Dock click with no visible window: show the existing timeline window instead of letting
    // SwiftUI create another one next to it.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // The MCP helper opens the app when nobody answers its socket; if this process is running
        // and still got that request, its socket was displaced. Take the path back.
        if !TestHostEnvironment.isRunningUnitTests { MCPBridgeServer.shared.ensureListening() }
        if !flag { showMainWindow() }
        return false
    }

    // A menu-bar app keeps running with no windows (e.g. "start minimized" hides them at launch).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard !TestHostEnvironment.isRunningUnitTests else { return }
        SettingsStore.shared.flush()
        // Ensure any open HEVC writers are flushed (best-effort with timeout)
        AppState.shared.captureManager.flushWriters()
        // Let Chromium and Electron apps drop the accessibility trees Direct mode asked for.
        AXManualAccessibilityLeases.shared.releaseAll()
        StorageMaintenanceManager.shared.stop()
        MCPBridgeServer.shared.stop()
        UsageTracker.shared.appWillTerminate()
        DisplayTopologyTracker.shared.appWillTerminate()
        UserDefaults.standard.synchronize()
    }
}
