import Testing
@testable import TimeScroll

/// The ingest queue drains only while ingest is on, one drain at a time, and never misses a record
/// that arrives during a drain.
struct IngestDrainGateTests {
  @Test func nothingDrainsWhileOff() {
    let gate = IngestDrainGate()
    #expect(!gate.request())
    #expect(!gate.isEnabled)
  }

  @Test func enablingStartsOneDrainThatEndsWhenEmpty() {
    let gate = IngestDrainGate()
    #expect(gate.enable())
    #expect(!gate.request(), "a drain is already running")
    #expect(gate.finishPass(), "the request during the drain gets one more pass")
    #expect(!gate.finishPass(), "nothing arrived since: the drain ends")
    #expect(gate.request(), "the next record starts a new drain")
  }

  @Test func aDrainWithoutRequestsEndsAfterOnePass() {
    let gate = IngestDrainGate()
    #expect(gate.enable())
    #expect(!gate.finishPass())
    #expect(gate.enable(), "re-enabling after the drain ended starts another")
  }

  @Test func disablingEndsTheDrainAndDropsRequests() {
    let gate = IngestDrainGate()
    #expect(gate.enable())
    #expect(!gate.request())
    gate.disable()
    #expect(!gate.isEnabled)
    #expect(!gate.finishPass(), "no further pass once ingest is off")
    #expect(!gate.request())
  }

  @Test func reEnablingDuringADrainContinuesItInsteadOfStartingASecond() {
    let gate = IngestDrainGate()
    #expect(gate.enable())
    gate.disable()
    #expect(!gate.enable(), "the running drain picks the work up")
    #expect(gate.finishPass())
    #expect(!gate.finishPass())
  }
}
