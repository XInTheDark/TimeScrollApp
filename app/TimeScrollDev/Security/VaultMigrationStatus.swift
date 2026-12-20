import Foundation

/// Progress of encrypting files captured before the vault was turned on, for the Security pane.
@MainActor
final class VaultMigrationStatus: ObservableObject {
  static let shared = VaultMigrationStatus()
  private init() {}

  /// Plaintext captures and posters left on disk, as of the last check (vault unlocked).
  @Published var remaining = 0
  @Published private(set) var isRunning = false
  private var runs = 0

  /// Passes can overlap (unlock while a retry is queued); running until the last one ends.
  func passBegan() { runs += 1; isRunning = true }
  func passEnded() { runs = max(0, runs - 1); isRunning = runs > 0 }
}
