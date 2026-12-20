import Testing
@testable import TimeScroll

struct VaultMigrationStatusTextTests {
  @Test func nothingLeftShowsNothing() {
    #expect(VaultMigrationStatusText.message(remaining: 0, isRunning: true, isUnlocked: true) == nil)
    #expect(VaultMigrationStatusText.message(remaining: 0, isRunning: false, isUnlocked: false) == nil)
    #expect(!VaultMigrationStatusText.canRetry(remaining: 0, isRunning: false, isUnlocked: true))
  }

  @Test func runningPass() {
    #expect(VaultMigrationStatusText.message(remaining: 1, isRunning: true, isUnlocked: true) == "Encrypting 1 earlier recording…")
    #expect(VaultMigrationStatusText.message(remaining: 12, isRunning: true, isUnlocked: true) == "Encrypting 12 earlier recordings…")
    #expect(!VaultMigrationStatusText.canRetry(remaining: 12, isRunning: true, isUnlocked: true))
  }

  @Test func lockedVault() {
    #expect(VaultMigrationStatusText.message(remaining: 1, isRunning: false, isUnlocked: false) == "1 earlier recording isn't encrypted yet. Unlock the vault to continue.")
    #expect(VaultMigrationStatusText.message(remaining: 3, isRunning: false, isUnlocked: false) == "3 earlier recordings aren't encrypted yet. Unlock the vault to continue.")
    #expect(!VaultMigrationStatusText.canRetry(remaining: 3, isRunning: false, isUnlocked: false))
  }

  @Test func finishedWithFailures() {
    #expect(VaultMigrationStatusText.message(remaining: 1, isRunning: false, isUnlocked: true) == "1 earlier recording couldn't be encrypted and is still stored unencrypted.")
    #expect(VaultMigrationStatusText.message(remaining: 2, isRunning: false, isUnlocked: true) == "2 earlier recordings couldn't be encrypted and are still stored unencrypted.")
    #expect(VaultMigrationStatusText.canRetry(remaining: 2, isRunning: false, isUnlocked: true))
  }

  @MainActor @Test func overlappingPassesStayRunningUntilTheLastEnds() {
    let status = VaultMigrationStatus.shared
    let before = status.isRunning
    status.passBegan()
    status.passBegan()
    status.passEnded()
    #expect(status.isRunning)
    status.passEnded()
    #expect(status.isRunning == before)
  }
}
