import Foundation

/// Times in MCP results are in the user's own time zone, with its offset, so an assistant sees
/// the clock the user saw.
enum MCPTime {
    static func iso(_ ms: Int64, timeZone: TimeZone = .current) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = timeZone
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000))
    }

    /// `yyyy-MM-dd` of the local day that starts at `ms`.
    static func day(_ ms: Int64, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000))
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
