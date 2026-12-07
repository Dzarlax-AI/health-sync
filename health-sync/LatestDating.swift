import Foundation

/// One rule for every metric: when today's value has not arrived, the screen
/// shows the latest known value together with its date. The date is the
/// server's; the app only decides whether it is worth showing (it is not for
/// today's own value) and how it reads («6 дек.»).
enum LatestDating {
    /// The calendar day of a server date or timestamp, or nil when unreadable.
    static func day(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let day = String(raw.trimmingCharacters(in: .whitespaces).prefix(10))
        return MetricDateWindow.date(day) == nil ? nil : day
    }

    /// True only when both days are readable and equal.
    static func isToday(_ date: String?, today: String?) -> Bool {
        guard let date = day(date), let today = day(today) else { return false }
        return date == today
    }

    /// The short date to show beside an older value. nil for today's value
    /// and for an unreadable date. An unknown "today" does not hide a known
    /// date: a dated older value must never pass for today's.
    static func shortDate(_ date: String?, today: String?, locale: Locale = DisplayFormat.locale) -> String? {
        guard let date = day(date), !isToday(date, today: today) else { return nil }
        return DisplayFormat.day(date, style: .short, locale: locale)
    }

    /// `text` alone for today's value, `text · 6 дек.` for an older one.
    static func labeled(_ text: String, date: String?, today: String?, locale: Locale = DisplayFormat.locale) -> String {
        guard let short = shortDate(date, today: today, locale: locale) else { return text }
        return "\(text) · \(short)"
    }
}

/// Decodes `T` or becomes nil; a malformed optional field never fails the
/// response it sits in (older and newer servers must keep working).
struct Lenient<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}

extension Lenient: Sendable where T: Sendable {}
extension Lenient: Equatable where T: Equatable {}
extension Lenient: Hashable where T: Hashable {}

/// `{ "value": 71, "date": "2026-12-06" }`: the latest known number and the
/// day it belongs to (`readiness_latest`, `energy_latest`).
struct DatedValue: Decodable, Sendable, Hashable {
    let value: Double
    let date: String

    enum CodingKeys: String, CodingKey { case value, date }

    init(value: Double, date: String) {
        self.value = value
        self.date = date
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let number = try c.decode(Double.self, forKey: .value)
        guard number.isFinite else {
            throw DecodingError.dataCorruptedError(forKey: .value, in: c, debugDescription: "not finite")
        }
        let raw = try c.decode(String.self, forKey: .date)
        guard let day = LatestDating.day(raw) else {
            throw DecodingError.dataCorruptedError(forKey: .date, in: c, debugDescription: "not a date")
        }
        value = number
        date = day
    }

    /// The score as a whole number, like the rings show it.
    var wholeNumber: Int { Int(value.rounded()) }
}
