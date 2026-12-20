import Foundation

/// When something was seen, short: "Today 14:05", "Yesterday 09:18", "Mon 7 Dec 16:15".
enum SearchDateText {
  static func text(_ ms: Int64, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
    let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
    var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    let time = date.formatted(style.hour().minute())
    if calendar.isDate(date, inSameDayAs: now) { return "Today \(time)" }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
      return "Yesterday \(time)"
    }
    style = calendar.component(.year, from: date) == calendar.component(.year, from: now)
      ? style.weekday(.abbreviated).day().month(.abbreviated)
      : style.day().month(.abbreviated).year()
    return "\(date.formatted(style)) \(time)"
  }

  static func minutes(_ visit: SearchRow.Visit) -> Int {
    max(1, Int((visit.endMs - visit.startMs) / 60_000))
  }
}
