import Foundation
import AppKit

extension AppDelegate {
    // MARK: - Dock icon policy
    func applyStartMinimizedIfNeeded() {
        let d = UserDefaults.standard
        let startMin = d.object(forKey: "settings.startMinimized") != nil ? d.bool(forKey: "settings.startMinimized") : false
        if startMin {
            for w in NSApp.windows { w.orderOut(nil) }
            NSApp.hide(nil)
        }
    }

    func installSettingsObservers() {
        // Observe settings changes on main actor
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.updateActivationPolicy()
                await AppState.shared.retryNewlyAuthorizedSourcesIfNeeded()
            }
        }
        // Polling approach is unnecessary; just update on demand using a KVO of windows and toggles below.
    }

    func installWindowObservers() {
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.updateActivationPolicy()
            }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] _ in
            // Defer to ensure window list updates
            DispatchQueue.main.async {
                Task { @MainActor in
                    self?.updateActivationPolicy()
                }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.updateActivationPolicy()
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.updateActivationPolicy()
            }
        }
    }

    // MARK: - Sleep/Wake handling
    func installSleepWakeObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        let sleepToken = nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            UsageTracker.shared.systemWillSleep()
            DisplayTopologyTracker.shared.systemWillSleep()
            Task { @MainActor in
                if SettingsStore.shared.autoLockOnSleep {
                    await VaultManager.shared.lock()
                }
            }
        }
        powerNotiTokens.append(sleepToken)
        let token = nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            UsageTracker.shared.systemDidWake()
            DisplayTopologyTracker.shared.systemDidWake()
            Task { @MainActor in
                guard let self else { return }
                let now = Date().timeIntervalSince1970
                if now - self.lastWakeRestartAt < 2.0 { return }
                self.lastWakeRestartAt = now
                try? await Task.sleep(nanoseconds: 800_000_000)
                if SettingsStore.shared.autoLockOnSleep, VaultManager.shared.isUnlocked {
                    await VaultManager.shared.lock()
                }
                await AppState.shared.restartCaptureIfRunning()
                self.refreshMenu()
            }
        }
        powerNotiTokens.append(token)
        let displayWakeToken = nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in AppState.shared.displaysDidChange() }
        }
        powerNotiTokens.append(displayWakeToken)
        let screensToken = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in AppState.shared.displaysDidChange() }
        }
        powerNotiTokens.append(screensToken)
    }

    // MARK: - Screensaver
    func installScreenSaverObserver() {
        guard screenSaverObserver == nil else { return }
        let observer = ScreenSaverObserver { isActive in
            AppState.shared.screenSaverDidChange(isActive: isActive)
        }
        observer.start()
        screenSaverObserver = observer
    }

    func updateActivationPolicy() {
        let anyVisible = NSApp.ts_hasVisibleUserWindow
        if anyVisible {
            NSApp.setActivationPolicy(.regular)
            return
        }
        let d = UserDefaults.standard
        let showDock = d.object(forKey: "settings.showDockIcon") != nil ? d.bool(forKey: "settings.showDockIcon") : true
        NSApp.setActivationPolicy(showDock ? .regular : .accessory)
    }

    func applyAutoStartCaptureIfNeeded() {
        let d = UserDefaults.standard
        let auto = d.object(forKey: "settings.startRecordingOnStart") != nil ? d.bool(forKey: "settings.startRecordingOnStart") : true
        guard auto else { return }

        let selection = CaptureModeSelection(defaults: d)
        guard selection.hasAnyCaptureEnabled else { return }

        Task { @MainActor in
            await AppState.shared.startCaptureIfNeeded()
            refreshMenu()
        }
    }
}
