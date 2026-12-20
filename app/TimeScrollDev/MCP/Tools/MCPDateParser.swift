import Foundation

/// Reads the dates and times assistants send. Anything without a UTC offset is in the user's
/// time zone, since that is the clock the user talks about.
enum MCPDateParser {
    /// A moment: an ISO 8601 date-time with or without an offset or fractional seconds.
    static func momentMs(_ text: String, timeZone: TimeZone = .current) -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let date = withOffset.date(from: trimmed) ?? withOffsetAndFraction.date(from: trimmed) {
            return ms(date)
        }
        for format in localFormats {
            let formatter = localFormatter(format, timeZone: timeZone)
            if let date = formatter.date(from: trimmed) { return ms(date) }
        }
        return nil
    }

    /// A moment, or a plain `yyyy-MM-dd` date: the start of that day, or with `endOfDay` its
    /// last millisecond.
    static func dateMs(_ text: String, endOfDay: Bool, timeZone: TimeZone = .current) -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let moment = momentMs(trimmed, timeZone: timeZone) { return moment }
        guard let day = localFormatter("yyyy-MM-dd", timeZone: timeZone).date(from: trimmed) else { return nil }
        guard endOfDay else { return ms(day) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let nextDay = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
        return ms(nextDay) - 1
    }

    private static let localFormats = ["yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm",
                                       "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"]
    private static let withOffset = ISO8601DateFormatter()
    private static let withOffsetAndFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static func localFormatter(_ format: String, timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.isLenient = false
        formatter.dateFormat = format
        return formatter
    }

    private static func ms(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
}
