import Foundation

/// The time filter's quick choices, by calendar day.
enum SearchTimePreset: CaseIterable, Sendable {
  case any, today, yesterday, week, month

  var title: String {
    switch self {
    case .any: return "Any time"
    case .today: return "Today"
    case .yesterday: return "Yesterday"
    case .week: return "Last 7 days"
    case .month: return "Last 30 days"
    }
  }

  func dates(now: Date = Date(), calendar: Calendar = .current) -> (start: Date?, end: Date?) {
    let today = calendar.startOfDay(for: now)
    let daysBack = { (days: Int) in calendar.date(byAdding: .day, value: -days, to: today) }
    switch self {
    case .any: return (nil, nil)
    case .today: return (today, nil)
    case .yesterday: return (daysBack(1), today.addingTimeInterval(-0.001))
    case .week: return (daysBack(6), nil)
    case .month: return (daysBack(29), nil)
    }
  }

  /// The choice these dates stand for; nil for dates picked by hand.
  static func matching(start: Date?, end: Date?, now: Date = Date(), calendar: Calendar = .current) -> SearchTimePreset? {
    allCases.first { preset in
      let dates = preset.dates(now: now, calendar: calendar)
      return dates.start == start && dates.end == end
    }
  }
}
