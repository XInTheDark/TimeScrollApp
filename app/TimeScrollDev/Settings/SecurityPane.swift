import SwiftUI
import AppKit

@MainActor
struct SecurityPane: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var vault = VaultManager.shared
    @ObservedObject var migration = VaultMigrationStatus.shared
    @State private var showVaultOnboarding: Bool = false
    @State private var showVaultPassphrase: Bool = false
    @State private var pendingEnableVault: Bool = false
    @State private var showVaultDisableSheet: Bool = false
    @State private var pendingDisableVault: Bool = false
    @State private var passphraseMode: VaultPassphraseSheet.Mode = .create
    @State private var startNewVault: Bool = false
    @State private var confirmNewVault: Bool = false
    var body: some View {
        Form {
            Section(header: Text("Encrypted Vault")) {
                Toggle("Enable encrypted vault", isOn: Binding(get: { settings.vaultEnabled }, set: { newVal in
                    if newVal {
                        pendingEnableVault = true
                        // Show onboarding/confirmation the first time (or if user hasn't opted out)
                        let seen = UserDefaults.standard.bool(forKey: "vault.onboardingShown")
                        if !seen {
                            showVaultOnboarding = true
                            return
                        }
                        presentPassphraseSheet()
                        return
                    } else {
                        // Intercept turning off to confirm. Keep toggle ON until confirmed.
                        if settings.vaultEnabled {
                            pendingDisableVault = true
                            showVaultDisableSheet = true
                            // Revert visual change for now
                            settings.vaultEnabled = true
                            return
                        }
                    }
                    settings.vaultEnabled = newVal
                }))
                Toggle("Allow screen capture while locked", isOn: $settings.captureWhileLocked)
                Text("Audio capture pauses while the vault is locked and resumes after unlock.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section(header: Text("Auto-lock")) {
                Toggle("Lock when the Mac sleeps", isOn: $settings.autoLockOnSleep)
                LabeledContent("After inactivity") {
                    SettingsNumberField(value: $settings.autoLockInactivityMinutes, formatter: Self.intFormatter, unit: "minutes")
                }
                Text("Locks when the Mac has had no keyboard or mouse input for this long. Set to 0 to turn off.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if settings.vaultEnabled {
            Section(header: Text("Status")) {
                LabeledContent(vault.isUnlocked ? "Unlocked" : "Locked") {
                    if vault.isUnlocked {
                        Button("Lock") { Task { await vault.lock() } }
                    } else {
                        Button("Unlock…") { Task { await vault.unlock(presentingWindow: NSApp.keyWindow) } }
                    }
                }
                if vault.needsRecoveryPassphrase && !vault.isUnlocked {
                    VaultRecoveryField()
                }
                if vault.queuedCount > 0 {
                    Text(VaultQueueText.waiting(vault.queuedCount)).font(.footnote).foregroundColor(.secondary)
                }
                if let message = VaultMigrationStatusText.message(remaining: migration.remaining,
                                                                  isRunning: migration.isRunning,
                                                                  isUnlocked: vault.isUnlocked) {
                    VaultMigrationStatusRow(
                        message: message,
                        canRetry: VaultMigrationStatusText.canRetry(remaining: migration.remaining,
                                                                    isRunning: migration.isRunning,
                                                                    isUnlocked: vault.isUnlocked),
                        onRetry: { VaultFileMigration.schedule() }
                    )
                }
            }
            }
        }
        .formStyle(.grouped)
        .vaultErrorAlert()
        .sheet(isPresented: $showVaultOnboarding) {
            VaultOnboardingSheet(onCancel: {
                // Revert toggle
                settings.vaultEnabled = false
                pendingEnableVault = false
                showVaultOnboarding = false
            }, onContinue: { dontShowAgain in
                if dontShowAgain {
                    UserDefaults.standard.set(true, forKey: "vault.onboardingShown")
                }
                showVaultOnboarding = false
                presentPassphraseSheet()
            })
        }
        .sheet(isPresented: $showVaultDisableSheet) {
            VaultDisableConfirmSheet(onCancel: {
                // Keep encryption ON
                pendingDisableVault = false
                showVaultDisableSheet = false
            }, onContinue: {
                // Turn off encryption and lock the vault immediately
                Task { @MainActor in await VaultManager.shared.disableVault() }
                pendingDisableVault = false
                showVaultDisableSheet = false
            })
        }
        .sheet(isPresented: $showVaultPassphrase) {
            VaultPassphraseSheet(mode: passphraseMode, onCancel: {
                settings.vaultEnabled = false
                pendingEnableVault = false
                startNewVault = false
                showVaultPassphrase = false
            }, onConfirm: { passphrase in
                showVaultPassphrase = false
                pendingEnableVault = false
                let replace = startNewVault
                startNewVault = false
                Task { @MainActor in await VaultManager.shared.enableVault(recoveryPassphrase: passphrase, startNewVault: replace) }
            }, onStartNewVault: {
                showVaultPassphrase = false
                confirmNewVault = true
            })
        }
        .alert("Start a New Vault?", isPresented: $confirmNewVault) {
            Button("Cancel", role: .cancel) {
                settings.vaultEnabled = false
                pendingEnableVault = false
            }
            Button("Start New Vault", role: .destructive) {
                startNewVault = true
                passphraseMode = .create
                showVaultPassphrase = true
            }
        } message: {
            Text("Snapshots encrypted by the existing vault can't be viewed with a new vault. A copy of the existing vault's recovery file is kept in the Vault folder.")
        }
    }

    private func presentPassphraseSheet() {
        startNewVault = false
        passphraseMode = vault.enableNeedsExistingPassphrase() ? .existingVault : .create
        showVaultPassphrase = true
    }

    private static let intFormatter: NumberFormatter = {
        let f = NumberFormatter(); f.numberStyle = .none; f.minimum = 0; f.maximum = 600; return f
    }()
}

@MainActor
private struct VaultOnboardingSheet: View {
    var onCancel: () -> Void
    var onContinue: (_ dontShowAgain: Bool) -> Void
    @State private var dontShow: Bool = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield").font(.system(size: 28))
                Text("Encrypted Vault (Beta)").font(.title3).bold()
            }
            Text("Before you enable encryption:")
                .font(.headline)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.yellow)
                    Text("The encrypted vault is in beta. Keep a backup of anything you can’t afford to lose.")
                }
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "cpu.fill").foregroundColor(.secondary)
                    Text("Capturing and viewing use more CPU with encryption on.")
                }
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "arrow.uturn.backward")
                    Text("You can turn off encryption later.")
                }
            }
            Toggle("Don't show this again", isOn: $dontShow)
                .toggleStyle(.checkbox)
                .padding(.top, 6)
            HStack {
                Spacer()
                Button("Cancel") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button("Continue") { onContinue(dontShow) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(minWidth: 520)
    }
}

@MainActor
private struct VaultDisableConfirmSheet: View {
    var onCancel: () -> Void
    var onContinue: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 28)).foregroundColor(.yellow)
                Text("Turn Off Encryption?").font(.title3).bold()
            }
            Text("If you turn off encryption:")
                .font(.headline)
            VStack(alignment: .leading, spacing: 8) {
                Label("New snapshots will be saved unencrypted.", systemImage: "doc")
                Label("Snapshots that are already encrypted stay encrypted on disk and can’t be viewed until you turn encryption back on.", systemImage: "lock")
            }
            HStack {
                Spacer()
                // Destructive: Return cancels instead of turning encryption off.
                Button("Cancel") { onCancel() }
                    .keyboardShortcut(.defaultAction)
                Button("Turn Off Encryption", role: .destructive) { onContinue() }
            }
        }

        .padding(18)
        .frame(minWidth: 520)
    }
}
