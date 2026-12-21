import SwiftUI
import AppKit
import Combine

struct OnboardingView: View {
    @EnvironmentObject var settings: SettingsStore

    @State private var currentStep = 0

    // Step 0: Capture mode
    @State private var useDirectMode = true

    // Step 1: Optional audio capture
    @State private var enableAudioFeature = false
    @State private var captureScreen = true
    @State private var captureMicrophone = false
    @State private var captureSystemAudio = false

    // Step 2: Vault
    @State private var enableVault = false
    @State private var showVaultPassphrase = false

    // Step 3: Excluded apps
    @State private var includeDefaultExclusions = true
    @State private var addedExclusions: [String] = []

    // Step 4: AI features
    @AppStorage("settings.mcpEnabled") private var mcpEnabled: Bool = false
    @State private var aiModeEnabled = true
    @State private var timeWarpEnabled = true

    // Step 5: Permissions
    @StateObject private var permissions = OnboardingPermissionMonitor()

    @State private var wentThroughFullFlow = false
    @State private var modelAvailabilityRevision = 0

    private let totalSteps = 6

    private var captureSelection: CaptureModeSelection {
        CaptureModeSelection(
            audioFeatureEnabled: enableAudioFeature,
            captureScreenEnabled: captureScreen,
            captureAudioEnabled: enableAudioFeature && (captureMicrophone || captureSystemAudio),
            captureMicrophoneEnabled: captureMicrophone,
            captureSystemAudioEnabled: captureSystemAudio
        )
    }

    var body: some View {
        VStack(spacing: 24) {
            header

            switch currentStep {
            case 0:
                captureModeStep
            case 1:
                audioCaptureStep
            case 2:
                vaultStep
            case 3:
                OnboardingExclusionsStep(includeDefaults: $includeDefaultExclusions, addedBundleIds: $addedExclusions)
            case 4:
                aiStep
            default:
                permissionsStep
            }

            Spacer()

            footer
        }
        .padding(24)
        .frame(width: 620, height: 540)
        .animation(.easeInOut, value: currentStep)
        .sheet(isPresented: $showVaultPassphrase) {
            VaultPassphraseSheet(onCancel: {
                showVaultPassphrase = false
                enableVault = false
                startCaptureAndClose()
            }, onConfirm: { passphrase in
                showVaultPassphrase = false
                startCaptureAndClose(vaultPassphrase: passphrase)
            })
        }
        .onAppear {
            useDirectMode = settings.textProcessingMode == .accessibility
            enableAudioFeature = settings.audioFeatureEnabled
            captureScreen = settings.captureScreenEnabled
            captureMicrophone = settings.captureMicrophoneEnabled
            captureSystemAudio = settings.captureSystemAudioEnabled
            let resuming = OnboardingResume.isPending()
            enableVault = settings.vaultEnabled || (resuming && OnboardingResume.pendingVaultEnable())
            includeDefaultExclusions = !settings.defaultExclusionsDeclined
            aiModeEnabled = settings.aiModeOn
            timeWarpEnabled = TimeWarpSettings.isEnabled()
            permissions.refresh()

            let existingSelection = CaptureModeSelection(settings: settings)
            let hasRequiredPermissions = Permissions.hasRequiredCapturePermissions(
                for: existingSelection,
                textProcessingMode: settings.textProcessingMode
            )

            if resuming {
                currentStep = totalSteps - 1
                wentThroughFullFlow = true
            } else if settings.onboardingCompleted && !hasRequiredPermissions {
                currentStep = totalSteps - 1
                wentThroughFullFlow = false
            } else {
                wentThroughFullFlow = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .whisperModelAvailabilityDidChange)
            .receive(on: RunLoop.main)) { _ in
                modelAvailabilityRevision &+= 1
            }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 52, height: 52)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.primary.opacity(0.1), lineWidth: 1))
                .shadow(color: .black.opacity(0.08), radius: 3, x: 0, y: 1)

            VStack(alignment: .leading, spacing: 4) {
                Text("Welcome to TimeScroll")
                    .font(.title2.weight(.semibold))
                Text(headerSubtitle)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if wentThroughFullFlow {
                stepIndicator
            }
        }
    }

    private var headerSubtitle: String {
        switch currentStep {
        case 0:
            return "Choose how TimeScroll captures text from your screen."
        case 1:
            return "Optionally add microphone or system-audio capture to your timeline."
        case 2:
            return "Keep your data secure with encryption."
        case 3:
            return "Choose which apps TimeScroll should never capture."
        case 4:
            return "Turn on extra features."
        default:
            return "Grant the permissions needed for your selected capture setup."
        }
    }

    private var stepIndicator: some View {
        HStack(spacing: 6) {
            ForEach(0..<totalSteps, id: \.self) { step in
                Circle()
                    .fill(step == currentStep ? Color.blue : Color.primary.opacity(0.2))
                    .frame(width: 8, height: 8)
            }
        }
    }

    private var captureModeStep: some View {
        VStack(spacing: 12) {
            OptionCard(
                icon: "accessibility",
                title: "Direct Mode",
                description: "Uses Accessibility API to read text directly. Much lower energy usage, but may rarely fail with some apps.",
                isSelected: useDirectMode
            )
            .onTapGesture { useDirectMode = true }

            OptionCard(
                icon: "doc.text.viewfinder",
                title: "OCR Mode",
                description: "Uses OCR to extract text from screenshots. Works with all apps and content, but uses more energy.",
                isSelected: !useDirectMode
            )
            .onTapGesture { useDirectMode = false }
        }
    }

    private var audioCaptureStep: some View {
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "waveform")
                        .font(.system(size: 28))
                        .foregroundStyle(.blue)
                        .frame(width: 40)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Optional Audio Capture")
                            .font(.headline)
                        Text("Add microphone or system-audio segments with Whisper transcripts, without changing the default screen-only workflow unless you opt in.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle("Enable audio capture features", isOn: $enableAudioFeature)
                    .toggleStyle(.switch)
                    .onChange(of: enableAudioFeature) { _, enabled in
                        if enabled && !captureScreen && !captureMicrophone && !captureSystemAudio {
                            captureScreen = true
                        }
                    }

                if enableAudioFeature {
                    Divider()

                    Toggle("Keep screen snapshots", isOn: $captureScreen)
                        .toggleStyle(.switch)
                    Toggle("Record microphone audio", isOn: $captureMicrophone)
                        .toggleStyle(.switch)
                    Toggle("Record system audio", isOn: $captureSystemAudio)
                        .toggleStyle(.switch)

                    VStack(alignment: .leading, spacing: 6) {
                        Label("System audio also needs Screen Recording permission.", systemImage: "display")
                        Label("Microphone audio uses a separate microphone permission.", systemImage: "mic")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                    if (captureMicrophone || captureSystemAudio),
                       !WhisperModelStore.isModelAvailable(settings.whisperModelID) {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Download the selected Whisper model before continuing.", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                            Button("Open Audio Preferences") {
                                _ = NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    if !captureSelection.hasAnyCaptureEnabled {
                        Label("Enable at least one capture source to continue.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                } else {
                    Text("Leave this off to keep TimeScroll in its current screen-only mode.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(20)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }

    private var vaultStep: some View {
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 32))
                        .foregroundStyle(.blue)
                        .frame(width: 40)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Encrypted Vault")
                            .font(.headline)
                        Text("Protect your captures with encryption. You unlock with Touch ID or your Mac password, and you'll set a recovery passphrase.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle("Enable encrypted vault", isOn: $enableVault)
                    .toggleStyle(.switch)
                    .padding(.top, 8)
            }
            .padding(20)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }

    private var aiStep: some View {
        VStack(spacing: 12) {
            TimeWarpOnboardingCard(isEnabled: $timeWarpEnabled)

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "bolt.horizontal")
                        .font(.system(size: 24))
                        .foregroundStyle(.purple)
                        .frame(width: 32)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("MCP Integration")
                            .font(.headline)
                        Text("Enables tools for AI assistants like Claude to search your TimeScroll history.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $mcpEnabled)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
            }
            .padding(16)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 24))
                        .foregroundStyle(.orange)
                        .frame(width: 32)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("AI Search Mode")
                            .font(.headline)
                        Text("Use NLP-based search to find content by meaning, not just keywords.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $aiModeEnabled)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
            }
            .padding(16)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Image(systemName: "text.alignleft")
                        .font(.system(size: 24))
                        .foregroundStyle(.blue)
                        .frame(width: 32)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Summaries")
                            .font(.headline)
                        Text("Summarize your day with a local Ollama model. You can choose a model later.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                SummarySetupControls(settings: settings)
                    .toggleStyle(.switch)
            }
            .padding(16)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }

    private var permissionRequirements: OnboardingPermissionRequirements {
        OnboardingPermissionRequirements(
            selection: captureSelection,
            directMode: useDirectMode,
            timeWarpEnabled: timeWarpEnabled,
            accessibilityGranted: permissions.status.accessibility
        )
    }

    private var permissionsStep: some View {
        OnboardingPermissionsStep(
            requirements: permissionRequirements,
            status: permissions.status,
            capturesOnlySystemAudio: captureSelection.capturesSystemAudio && !captureSelection.capturesScreen,
            monitor: permissions
        )
    }

    private var footer: some View {
        HStack {
            if currentStep > 0 && wentThroughFullFlow {
                Button("Back") {
                    currentStep -= 1
                }
                .keyboardShortcut(.cancelAction)
            }

            Spacer()

            if currentStep < totalSteps - 1 {
                Button("Continue") {
                    currentStep += 1
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canContinue)
            } else if permissionsMissing {
                // Not the Return default: it restarts the app, which a stray key press should not.
                Button("I've Granted Permissions") {
                    relaunchToPickUpPermissions()
                }
                .buttonStyle(.borderedProminent)
                .help("Restarts TimeScroll so it detects the new permissions.")
            } else {
                Button("Start TimeScroll") {
                    startCaptureAndClose()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canProceed)
            }
        }
    }

    private var canContinue: Bool {
        if currentStep == 1 {
            guard captureSelection.hasAnyCaptureEnabled else { return false }
            if captureSelection.capturesAudio {
                return WhisperModelStore.isModelAvailable(settings.whisperModelID)
            }
        }
        return true
    }

    private var permissionsMissing: Bool {
        permissionRequirements.missingRequired(in: permissions.status)
    }

    private var canProceed: Bool {
        captureSelection.hasAnyCaptureEnabled && !permissionsMissing
    }

    /// Screen Recording grants only reach a newly launched process, so save the choices made so far
    /// and reopen on this step.
    private func relaunchToPickUpPermissions() {
        if wentThroughFullFlow {
            saveChoices()
            OnboardingResume.markForRelaunch(enableVault: enableVault)
        }
        AppRelauncher.relaunch()
    }

    private func saveChoices() {
        settings.textProcessingMode = useDirectMode ? .accessibility : .ocr
        settings.audioFeatureEnabled = enableAudioFeature
        settings.captureScreenEnabled = captureScreen
        settings.captureAudioEnabled = enableAudioFeature && (captureMicrophone || captureSystemAudio)
        settings.captureMicrophoneEnabled = captureMicrophone
        settings.captureSystemAudioEnabled = captureSystemAudio
        settings.blacklistBundleIds = DefaultExcludedApps.applyingOnboardingChoice(
            list: settings.blacklistBundleIds,
            includeDefaults: includeDefaultExclusions,
            wasIncludingDefaults: !settings.defaultExclusionsDeclined,
            added: addedExclusions
        )
        settings.defaultExclusionsDeclined = !includeDefaultExclusions
        addedExclusions = []
        settings.aiModeOn = aiModeEnabled
        TimeWarpOnboardingCard.apply(timeWarpEnabled)
    }

    private func startCaptureAndClose(vaultPassphrase: String? = nil) {
        // Turning the vault on needs a recovery passphrase first.
        if wentThroughFullFlow, enableVault, !VaultManager.shared.isVaultEnabled, vaultPassphrase == nil {
            showVaultPassphrase = true
            return
        }
        OnboardingResume.clear()
        if wentThroughFullFlow {
            saveChoices()
            settings.onboardingCompleted = true
            UserDefaults.standard.set(true, forKey: AppDelegate.summarySetupShownKey)
        }

        Task { @MainActor in
            if wentThroughFullFlow {
                if let vaultPassphrase {
                    await VaultManager.shared.enableVault(recoveryPassphrase: vaultPassphrase)
                } else if !enableVault, VaultManager.shared.isVaultEnabled {
                    await VaultManager.shared.disableVault()
                }
            }
            // Capture may already be running when onboarding is repeated.
            await AppState.shared.captureManager.refreshExclusions()
            await AppState.shared.startCaptureIfNeeded()
            NSApp.windows.first(where: { $0.identifier?.rawValue == "OnboardingWindow" })?.close()
        }
    }
}

private struct OptionCard: View {
    let icon: String
    let title: String
    let description: String
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 24))
                .frame(width: 32)
                .foregroundStyle(isSelected ? .blue : .secondary)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()

            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.blue)
                    .font(.title3)
            }
        }
        .padding(16)
        .background(isSelected ? Color.blue.opacity(0.1) : Color.primary.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(isSelected ? Color.blue : Color.clear, lineWidth: 2)
        )
        .contentShape(Rectangle())
    }
}

#if DEBUG
struct OnboardingView_Previews: PreviewProvider {
    static var previews: some View {
        OnboardingView()
            .environmentObject(SettingsStore.shared)
            .frame(width: 620)
            .padding()
    }
}
#endif
