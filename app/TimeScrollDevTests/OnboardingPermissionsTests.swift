import AppKit
import Foundation
import Testing
@testable import TimeScroll

@Suite struct OnboardingPermissionRequirementsTests {
  private let screenOnly = CaptureModeSelection(
    audioFeatureEnabled: false, captureScreenEnabled: true, captureAudioEnabled: false,
    captureMicrophoneEnabled: false, captureSystemAudioEnabled: false)
  private let micOnly = CaptureModeSelection(
    audioFeatureEnabled: true, captureScreenEnabled: false, captureAudioEnabled: true,
    captureMicrophoneEnabled: true, captureSystemAudioEnabled: false)
  private let none = OnboardingPermissionStatus(screenRecording: false, accessibility: false, microphone: false)
  private let all = OnboardingPermissionStatus(screenRecording: true, accessibility: true, microphone: true)

  @Test func directModeRequiresScreenAndAccessibility() {
    let r = OnboardingPermissionRequirements(selection: screenOnly, directMode: true,
                                             timeWarpEnabled: false, accessibilityGranted: false)
    #expect(r.showsScreenRecording && r.showsAccessibility && r.requiresAccessibility)
    #expect(!r.showsMicrophone)
    #expect(r.missingRequired(in: none))
    #expect(r.missingRequired(in: .init(screenRecording: true, accessibility: false, microphone: false)))
    #expect(r.missingRequired(in: .init(screenRecording: false, accessibility: true, microphone: false)))
    #expect(!r.missingRequired(in: .init(screenRecording: true, accessibility: true, microphone: false)))
  }

  @Test func timeWarpShowsAccessibilityWithoutRequiringIt() {
    let r = OnboardingPermissionRequirements(selection: screenOnly, directMode: false,
                                             timeWarpEnabled: true, accessibilityGranted: false)
    #expect(r.showsAccessibility && !r.requiresAccessibility)
    #expect(!r.missingRequired(in: .init(screenRecording: true, accessibility: false, microphone: false)))
  }

  @Test func legacyModeWithoutTimeWarpHidesAccessibilityUnlessAlreadyGranted() {
    let hidden = OnboardingPermissionRequirements(selection: screenOnly, directMode: false,
                                                  timeWarpEnabled: false, accessibilityGranted: false)
    #expect(!hidden.showsAccessibility)
    let shown = OnboardingPermissionRequirements(selection: screenOnly, directMode: false,
                                                 timeWarpEnabled: false, accessibilityGranted: true)
    #expect(shown.showsAccessibility && !shown.requiresAccessibility)
  }

  @Test func microphoneOnlyCaptureNeedsOnlyMicrophone() {
    let r = OnboardingPermissionRequirements(selection: micOnly, directMode: false,
                                             timeWarpEnabled: false, accessibilityGranted: false)
    #expect(r.showsMicrophone && !r.showsScreenRecording)
    #expect(r.missingRequired(in: none))
    #expect(!r.missingRequired(in: .init(screenRecording: false, accessibility: false, microphone: true)))
  }

  @Test func everythingGrantedIsNeverMissing() {
    let r = OnboardingPermissionRequirements(selection: micOnly, directMode: true,
                                             timeWarpEnabled: true, accessibilityGranted: true)
    #expect(!r.missingRequired(in: all))
  }
}

@MainActor
@Suite struct OnboardingPermissionMonitorTests {
  final class FakeReader {
    var status = OnboardingPermissionStatus(screenRecording: false, accessibility: false, microphone: false)
    var reads = 0
  }

  @Test func readsOnceAtStart() {
    let fake = FakeReader()
    let monitor = OnboardingPermissionMonitor(notificationCenter: NotificationCenter()) {
      fake.reads += 1; return fake.status
    }
    #expect(fake.reads == 1)
    #expect(!monitor.status.accessibility)
  }

  @Test func becomingActivePicksUpNewGrants() {
    let center = NotificationCenter()
    let fake = FakeReader()
    let monitor = OnboardingPermissionMonitor(notificationCenter: center) { fake.status }
    fake.status.accessibility = true
    fake.status.microphone = true
    center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    #expect(monitor.status.accessibility && monitor.status.microphone)
    #expect(!monitor.status.screenRecording)
  }

  @Test func otherNotificationsDoNotRefresh() {
    let center = NotificationCenter()
    let fake = FakeReader()
    let monitor = OnboardingPermissionMonitor(notificationCenter: center) {
      fake.reads += 1; return fake.status
    }
    fake.status.accessibility = true
    center.post(name: NSApplication.didResignActiveNotification, object: nil)
    #expect(fake.reads == 1)
    #expect(!monitor.status.accessibility)
  }

  @Test func revokedPermissionIsPickedUpToo() {
    let center = NotificationCenter()
    let fake = FakeReader()
    fake.status = .init(screenRecording: true, accessibility: true, microphone: true)
    let monitor = OnboardingPermissionMonitor(notificationCenter: center) { fake.status }
    fake.status.accessibility = false
    center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    #expect(!monitor.status.accessibility)
  }

  @Test func releasedMonitorStopsListening() {
    let center = NotificationCenter()
    let fake = FakeReader()
    var monitor: OnboardingPermissionMonitor? = OnboardingPermissionMonitor(notificationCenter: center) {
      fake.reads += 1; return fake.status
    }
    _ = monitor
    monitor = nil
    center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    #expect(fake.reads == 1)
  }
}

@Suite struct OnboardingResumeTests {
  private func makeDefaults() -> UserDefaults {
    let suite = "OnboardingResumeTests.\(UUID().uuidString)"
    let d = UserDefaults(suiteName: suite)!
    d.removePersistentDomain(forName: suite)
    return d
  }

  @Test func nothingPendingByDefault() {
    let d = makeDefaults()
    #expect(!OnboardingResume.isPending(defaults: d))
    #expect(!OnboardingResume.pendingVaultEnable(defaults: d))
  }

  @Test func markKeepsVaultChoiceUntilCleared() {
    let d = makeDefaults()
    OnboardingResume.markForRelaunch(enableVault: true, defaults: d)
    #expect(OnboardingResume.isPending(defaults: d))
    #expect(OnboardingResume.pendingVaultEnable(defaults: d))
    OnboardingResume.clear(defaults: d)
    #expect(!OnboardingResume.isPending(defaults: d))
    #expect(!OnboardingResume.pendingVaultEnable(defaults: d))
  }

  @Test func secondMarkOverwritesVaultChoice() {
    let d = makeDefaults()
    OnboardingResume.markForRelaunch(enableVault: true, defaults: d)
    OnboardingResume.markForRelaunch(enableVault: false, defaults: d)
    #expect(OnboardingResume.isPending(defaults: d))
    #expect(!OnboardingResume.pendingVaultEnable(defaults: d))
  }
}
