import Foundation

/// A pasted Unix timestamp or date, and the same moment written the ways logs and
/// databases write it. A number's unit follows its size, as a log line gives no hint:
/// 10 digits are seconds, 13 milliseconds, 16 microseconds, 19 nanoseconds.
public enum Timestamp {
    public enum Unit: Sendable, Equatable {
        case seconds, milliseconds, microseconds, nanoseconds

        public var title: String {
            switch self {
            case .seconds: "秒"
            case .milliseconds: "毫秒"
            case .microseconds: "微秒"
            case .nanoseconds: "纳秒"
            }
        }

        var perSecond: Double {
            switch self {
            case .seconds: 1
            case .milliseconds: 1e3
            case .microseconds: 1e6
            case .nanoseconds: 1e9
            }
        }
    }

    public enum Reading: Sendable, Equatable {
        /// A number, in the unit its size suggests.
        case unix(Date, Unit)
        /// A date as text. `zoneAssumed` when it named no zone and `timeZone` was taken.
        case text(Date, zoneAssumed: Bool)

        public var date: Date {
            switch self {
            case .unix(let date, _), .text(let date, _): date
            }
        }
    }

    public struct Row: Sendable, Equatable, Identifiable {
        public let title: String
        public let value: String
        public var id: String { title }
    }

    /// Nil when `input` is neither a number nor a date in a known format. A date without
    /// a zone is read in `timeZone`.
    public static func read(_ input: String, timeZone: TimeZone) -> Reading? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let number = Double(text), text.allSatisfy({ $0.isNumber || $0 == "." || $0 == "-" }) {
            let unit = unit(for: abs(number))
            let seconds = number / unit.perSecond
            return isWithinRange(seconds) ? .unix(Date(timeIntervalSince1970: seconds), unit) : nil
        }
        if let date = isoDate(text) { return .text(date, zoneAssumed: false) }
        if let date = plainDate(text, timeZone: timeZone) { return .text(date, zoneAssumed: true) }
        return nil
    }

    /// Within ±100,000 years of 1970: every conversion below stays inside `Int64`.
    /// Pasted numbers and a token's claims can be anything.
    public static func isWithinRange(_ seconds: Double) -> Bool {
        seconds.isFinite && abs(seconds) < 3e12
    }

    static func unit(for magnitude: Double) -> Unit {
        switch magnitude {
        case ..<1e11: .seconds
        case ..<1e14: .milliseconds
        case ..<1e17: .microseconds
        default: .nanoseconds
        }
    }

    /// The moment as seconds, milliseconds, in `timeZone`, in Beijing time when that is
    /// another zone, and as UTC ISO 8601.
    public static func rows(for date: Date, timeZone: TimeZone) -> [Row] {
        let seconds = date.timeIntervalSince1970
        var rows = [
            Row(title: "Unix 秒", value: String(Int64(seconds.rounded(.down)))),
            Row(title: "Unix 毫秒", value: String(Int64((seconds * 1000).rounded(.down)))),
            Row(title: "本地时间", value: local(date, in: timeZone)),
        ]
        let beijing = TimeZone(identifier: "Asia/Shanghai")!
        if timeZone.secondsFromGMT(for: date) != beijing.secondsFromGMT(for: date) {
            rows.append(Row(title: "北京时间", value: local(date, in: beijing)))
        }
        rows.append(Row(title: "UTC", value: iso(date)))
        return rows
    }

    /// `2026-12-08 21:30:05.123 GMT+8`, the milliseconds only when there are some.
    public static func local(_ date: Date, in timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        let hasMilliseconds = Int((date.timeIntervalSince1970 * 1000).rounded(.down)) % 1000 != 0
        formatter.dateFormat = hasMilliseconds ? "yyyy-MM-dd HH:mm:ss.SSS" : "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date) + " " + offset(timeZone.secondsFromGMT(for: date))
    }

    static func offset(_ seconds: Int) -> String {
        let hours = seconds / 3600
        let minutes = abs(seconds % 3600) / 60
        let sign = seconds < 0 ? "-" : "+"
        return "GMT\(sign)\(abs(hours))" + (minutes == 0 ? "" : String(format: ":%02d", minutes))
    }

    static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func isoDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime, .withFractionalSeconds],
                                                       [.withInternetDateTime]] {
            formatter.formatOptions = options
            // A space between date and time, as databases print it.
            if let date = formatter.date(from: text.replacingOccurrences(of: " ", with: "T")) { return date }
        }
        return nil
    }

    static let plainFormats = [
        "yyyy-MM-dd HH:mm:ss.SSS", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss",
        "yyyy-MM-dd HH:mm", "yyyy/MM/dd HH:mm:ss", "yyyy/MM/dd HH:mm", "yyyy-MM-dd", "yyyy/MM/dd",
    ]

    private static func plainDate(_ text: String, timeZone: TimeZone) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.isLenient = false
        for format in plainFormats {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
}
