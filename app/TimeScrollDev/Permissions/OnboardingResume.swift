import Foundation

/// Remembers that setup relaunched TimeScroll to pick up new permissions, so the next launch
/// reopens setup on the permissions step instead of starting over or starting capture.
enum OnboardingResume {
  static let resumeKey = "onboarding.resumeAtPermissions"
  /// The vault is only turned on after the recovery passphrase, so its choice is kept here until then.
  static let pendingVaultKey = "onboarding.pendingVaultEnable"

  static func markForRelaunch(enableVault: Bool, defaults: UserDefaults = .standard) {
    defaults.set(true, forKey: resumeKey)
    defaults.set(enableVault, forKey: pendingVaultKey)
  }

  static func isPending(defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: resumeKey)
  }

  static func pendingVaultEnable(defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: pendingVaultKey)
  }

  static func clear(defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: resumeKey)
    defaults.removeObject(forKey: pendingVaultKey)
  }
}
