import Foundation

/// How the app describes captures taken while the vault was locked that are not yet in the
/// timeline. Pure, so it can be tested.
enum VaultQueueText {
  /// "3 captures waiting to be added".
  static func waiting(_ count: Int) -> String {
    count == 1 ? "1 capture waiting to be added" : "\(count) captures waiting to be added"
  }

  /// For the locked view, where the user can act on it.
  static func addedAfterUnlock(_ count: Int) -> String {
    count == 1
      ? "1 capture made while locked will be added when you unlock."
      : "\(count) captures made while locked will be added when you unlock."
  }
}
