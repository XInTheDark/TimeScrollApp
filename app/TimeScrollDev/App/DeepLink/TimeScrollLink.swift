import Foundation

/// A `timescroll://` link. It can only name a moment, so opening one never does more than
/// show that moment: no search text, no path, no action.
enum TimeScrollLink: Equatable {
  case moment(timeMs: Int64)

  static let scheme = "timescroll"
  /// 2020-01-01 UTC. Nothing was captured before TimeScroll existed.
  static let earliestMs: Int64 = 1_577_836_800_000
  private static let dayMs: Int64 = 86_400_000

  /// Nil for anything but `timescroll://moment?t=<ms>` with a time between 2020 and a day from
  /// `nowMs`. Other query items are ignored.
  init?(url: URL, nowMs: Int64) {
    guard url.scheme?.lowercased() == Self.scheme,
          url.host?.lowercased() == "moment",
          let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
          let text = items.first(where: { $0.name == "t" })?.value,
          let timeMs = Int64(text),
          timeMs >= Self.earliestMs, timeMs <= nowMs + Self.dayMs else { return nil }
    self = .moment(timeMs: timeMs)
  }

  var string: String {
    switch self {
    case let .moment(timeMs): return "\(Self.scheme)://moment?t=\(timeMs)"
    }
  }

  static func moment(_ timeMs: Int64) -> String { TimeScrollLink.moment(timeMs: timeMs).string }
}
