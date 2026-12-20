import Foundation

/// The Security pane's line about earlier recordings that are not encrypted yet. Pure, so it is
/// unit-tested; nil when there is nothing to report.
enum VaultMigrationStatusText {
  static func message(remaining: Int, isRunning: Bool, isUnlocked: Bool) -> String? {
    guard remaining > 0 else { return nil }
    let one = remaining == 1
    let count = one ? "1 earlier recording" : "\(remaining.formatted()) earlier recordings"
    if isRunning { return "Encrypting \(count)…" }
    if !isUnlocked { return "\(count) \(one ? "isn't" : "aren't") encrypted yet. Unlock the vault to continue." }
    return "\(count) couldn't be encrypted and \(one ? "is" : "are") still stored unencrypted."
  }

  /// Retrying makes sense only once a pass has finished with files left over.
  static func canRetry(remaining: Int, isRunning: Bool, isUnlocked: Bool) -> Bool {
    remaining > 0 && !isRunning && isUnlocked
  }
}
