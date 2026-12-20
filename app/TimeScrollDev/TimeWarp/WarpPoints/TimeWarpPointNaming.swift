import Foundation

/// The user's say over a Warp point that is already stored: name it, keep it as is, or discard it.
/// The first decision counts, and it may come before the point's id does.
@MainActor
final class TimeWarpPointNaming {
  enum Decision: Equatable {
    case keep(name: String)
    case discard
  }

  private var id: Int64?
  private var decision: Decision?
  private var isApplied = false
  private let rename: (Int64, String) -> Void
  private let discard: (Int64) -> Void

  init(rename: @escaping (Int64, String) -> Void, discard: @escaping (Int64) -> Void) {
    self.rename = rename
    self.discard = discard
  }

  func recorded(id: Int64) {
    self.id = id
    apply()
  }

  func decide(_ decision: Decision) {
    guard self.decision == nil else { return }
    self.decision = decision
    apply()
  }

  private func apply() {
    guard !isApplied, let id, let decision else { return }
    isApplied = true
    switch decision {
    case let .keep(name):
      if !name.isEmpty { rename(id, name) }
    case .discard:
      discard(id)
    }
  }
}
