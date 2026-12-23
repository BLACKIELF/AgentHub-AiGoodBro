import Foundation

/// Configure once, then use Foundation's thread-safe read operations only.
/// Keep separate entries for default vs explicit locale and calendar settings.
enum PresentationFormatters {
    private struct DateKey: Hashable {
        let pattern: String
        let locale: Locale?
        let currentLocale: Locale
        let zone: TimeZone
        let calendar: Calendar?
    }

    private struct NumberKey: Hashable {
        let locale: Locale
        let style: NumberFormatter.Style
        let minimum: Int?
        let maximum: Int?
    }

    private static let lock = NSLock()
    private static var dates: [DateKey: DateFormatter] = [:]
    private static var numbers: [NumberKey: NumberFormatter] = [:]

    static func date(_ pattern: String, locale: Locale? = nil, zone: TimeZone, calendar: Calendar? = nil) -> DateFormatter {
        let key = DateKey(pattern: pattern, locale: locale, currentLocale: .current, zone: zone, calendar: calendar)
        return lock.withLock {
            if let cached = dates[key] { return cached }
            let formatter = DateFormatter()
            if let locale { formatter.locale = locale }
            if let calendar { formatter.calendar = calendar }
            formatter.timeZone = zone
            formatter.dateFormat = pattern
            if dates.count >= 48 { dates.removeAll(keepingCapacity: true) }
            dates[key] = formatter
            return formatter
        }
    }

    static func day(_ calendar: Calendar) -> DateFormatter {
        date("yyyy-MM-dd", locale: Locale(identifier: "en_US_POSIX"), zone: calendar.timeZone, calendar: calendar)
    }

    static func number(_ locale: Locale, style: NumberFormatter.Style = .decimal, minimum: Int? = nil, maximum: Int? = nil) -> NumberFormatter {
        let key = NumberKey(locale: locale, style: style, minimum: minimum, maximum: maximum)
        return lock.withLock {
            if let cached = numbers[key] { return cached }
            let formatter = NumberFormatter()
            formatter.locale = locale
            formatter.numberStyle = style
            if style == .currency { formatter.currencyCode = "USD" }
            if let maximum { formatter.maximumFractionDigits = maximum }
            if let minimum { formatter.minimumFractionDigits = minimum }
            if numbers.count >= 32 { numbers.removeAll(keepingCapacity: true) }
            numbers[key] = formatter
            return formatter
        }
    }
}
