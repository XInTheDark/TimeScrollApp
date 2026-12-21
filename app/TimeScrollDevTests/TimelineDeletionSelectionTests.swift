import Foundation
import Testing
@testable import TimeScroll

/// After a delete the selection stays put when it can, and otherwise stays on the same display.
struct TimelineDeletionSelectionTests {
  private func screen(_ id: Int64, at ms: Int64, display: String?) -> SnapshotMeta {
    SnapshotMeta(id: id, startedAtMs: ms, endedAtMs: nil, path: "/m/\(id).heic", appBundleId: "com.a", appName: "A",
                 thumbPath: nil, captureKind: .screen, audioSourceKind: nil, audioAssetId: nil, audioDurationMs: nil,
                 displayKey: display)
  }

  @Test func nothingLeftSelectsNothing() {
    let only = screen(1, at: 1_000, display: nil)
    #expect(TimelineDeletionSelection.index(afterDeleting: only, at: 0, selectedId: 1, remaining: [], keepsToDisplay: false) == -1)
  }

  /// One display: the next older row takes the deleted one's place, the newest remaining at the end.
  @Test func withOneDisplayTheNextRowIsSelected() {
    let rows = [screen(3, at: 3_000, display: nil), screen(2, at: 2_000, display: nil), screen(1, at: 1_000, display: nil)]
    let withoutMiddle = [rows[0], rows[2]]
    #expect(TimelineDeletionSelection.index(afterDeleting: rows[1], at: 1, selectedId: 2, remaining: withoutMiddle,
                                            keepsToDisplay: false) == 1)
    let withoutLast = [rows[0], rows[1]]
    #expect(TimelineDeletionSelection.index(afterDeleting: rows[2], at: 2, selectedId: 1, remaining: withoutLast,
                                            keepsToDisplay: false) == 1)
  }

  /// Deleting from another display's tile must not move the selection to the deleted row's place.
  @Test func deletingAnotherRowKeepsWhatWasSelected() {
    let a = screen(4, at: 4_000, display: "A"), b = screen(3, at: 3_900, display: "B")
    let older = screen(2, at: 2_000, display: "A")
    let remaining = [a, older]
    #expect(TimelineDeletionSelection.index(afterDeleting: b, at: 1, selectedId: 2, remaining: remaining,
                                            keepsToDisplay: false) == 1)
    #expect(TimelineDeletionSelection.index(afterDeleting: b, at: 1, selectedId: 4, remaining: remaining,
                                            keepsToDisplay: true) == 0)
  }

  /// Showing one of two displays: the neighbour in the list belongs to the other one.
  @Test func deletingTheSelectedFrameStaysOnItsDisplay() {
    let rows = [screen(6, at: 6_000, display: "B"), screen(5, at: 5_000, display: "A"), screen(4, at: 4_900, display: "B"),
                screen(3, at: 4_800, display: "B"), screen(2, at: 2_000, display: "A")]
    let remaining = [rows[0], rows[2], rows[3], rows[4]]
    let index = TimelineDeletionSelection.index(afterDeleting: rows[1], at: 1, selectedId: 5, remaining: remaining,
                                                keepsToDisplay: true)
    #expect(remaining[index].id == 2)
    // In All mode, or with one display, the neighbour is fine.
    #expect(TimelineDeletionSelection.index(afterDeleting: rows[1], at: 1, selectedId: 5, remaining: remaining,
                                            keepsToDisplay: false) == 1)
  }

  /// The display's last frame is gone: fall back to the neighbour rather than selecting nothing.
  @Test func withNoOtherFrameOfThatDisplayTheNeighbourIsSelected() {
    let gone = screen(5, at: 5_000, display: "A")
    let remaining = [screen(6, at: 6_000, display: "B"), screen(4, at: 4_000, display: "B")]
    #expect(TimelineDeletionSelection.index(afterDeleting: gone, at: 1, selectedId: 5, remaining: remaining,
                                            keepsToDisplay: true) == 1)
  }
}
