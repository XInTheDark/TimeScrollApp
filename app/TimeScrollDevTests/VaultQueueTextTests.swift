import Testing
@testable import TimeScroll

struct VaultQueueTextTests {
  @Test func oneCaptureIsSingular() {
    #expect(VaultQueueText.waiting(1) == "1 capture waiting to be added")
    #expect(VaultQueueText.addedAfterUnlock(1) == "1 capture made while locked will be added when you unlock.")
  }

  @Test func severalCapturesArePlural() {
    #expect(VaultQueueText.waiting(240) == "240 captures waiting to be added")
    #expect(VaultQueueText.addedAfterUnlock(2) == "2 captures made while locked will be added when you unlock.")
  }
}
