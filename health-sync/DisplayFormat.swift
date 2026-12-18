import Foundation
import SwiftUI

/// Locale-aware presentation of numbers and dates for UI chrome.
///
/// Server dates are calendar days ("2026-09-26"). They are parsed and
/// formatted in GMT so the shown day never shifts with the device offset.
/// The Serbian string catalog is written in Latin script, while Foundation
/// formats `sr` in Cyrillic, so Serbian formatting is forced to `sr-Latn`.
/// Use these helpers (or `Text(verbatim:)` with their output) instead of
/// `Text(date, format:)`: overriding SwiftUI's environment locale with
/// `sr-Latn` makes SwiftUI miss the `sr` string catalog.
enum DisplayFormat {
    enum DayStyle {
        /// Page headers: "Saturday, September 26".
        case header
        /// Captions and rows: "Sep 26, 2026".
        case caption
        /// Compact chart and list labels: "Sep 26".
        case short
        /// Narrowest chart labels at accessibility sizes: "09/26" / "26.09.".
        case numeric
    }

    /// The locale used for every formatter in the app.
    static var locale: Locale { formattingLocale(for: .autoupdatingCurrent) }

    static func formattingLocale(for base: Locale) -> Locale {
        guard base.language.languageCode == .serbian, base.language.script != .latin else { return base }
        var components = Locale.Components(locale: base)
        components.languageComponents.script = .latin
        return Locale(components: components)
    }

    // MARK: Numbers

    /// Compact metric value: whole numbers without decimals, values under 100
    /// with one decimal, larger values rounded. Grouping and the decimal
    /// separator follow the locale ("12,000" / "12 000", "56.4" / "56,4").
    static func number(_ value: Double, locale: Locale = locale) -> String {
        let isWhole = value == value.rounded() && abs(value) < 1_000_000
        let digits = !isWhole && abs(value) < 100 ? 1 : 0
        return value.formatted(.number.precision(.fractionLength(digits)).locale(locale))
    }

    /// "7 h 38 min" in a narrow ring: breaks only between "7 h" and "38 min".
    static func breakingBetweenUnits(_ text: String) -> String {
        keepingUnits(text).replacingOccurrences(of: "(\\p{L}\\.?)\u{A0}(?=\\d)", with: "$1 ", options: .regularExpression)
    }

    /// A server caption used as a headline starts with a capital letter.
    static func sentenceStart(_ text: String) -> String {
        text.prefix(1).localizedUppercase + text.dropFirst()
    }

    /// Server copy whose lines may break between words but not inside
    /// "8 h 35 min" or "breaths/min"; a range may break after its dash,
    /// or long units would be hyphenated. Adds only non-breaking
    /// spaces and invisible joiners, for display.
    static func keepingUnits(_ text: String) -> String {
        text.replacing(/(\d) (?=[\p{L}%°])/) { "\($0.output.1)\u{00A0}" }
            .replacing(/(\d\x{A0}\p{L}{1,2}) (?=\d)/) { "\($0.output.1)\u{00A0}" }
            .replacingOccurrences(of: "/", with: "\u{2060}/\u{2060}")
    }

    // MARK: Dates

    /// Parses a server calendar day. A full timestamp is accepted and its
    /// date part is used.
    static func isoDay(_ raw: String) -> Date? {
        MetricDateWindow.date(String(raw.trimmingCharacters(in: .whitespaces).prefix(10)))
    }

    /// Formats a server calendar day, or returns the input unchanged when it
    /// is not a date, so unexpected server values stay visible.
    static func day(_ raw: String, style: DayStyle = .caption, locale: Locale = locale) -> String {
        guard let date = isoDay(raw) else { return raw }
        return day(date, style: style, locale: locale)
    }

    /// Formats a calendar-day `Date` that was parsed in GMT.
    static func day(_ date: Date, style: DayStyle = .caption, locale: Locale = locale) -> String {
        date.formatted(dayStyle(style, locale: locale))
    }

    static func dayStyle(_ style: DayStyle, locale: Locale = locale) -> Date.FormatStyle {
        let base = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale,
                                    calendar: gmtCalendar(locale), timeZone: .gmt)
        switch style {
        case .header: return base.weekday(.wide).day().month(.wide)
        case .caption: return Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale,
                                               calendar: gmtCalendar(locale), timeZone: .gmt)
        case .short: return base.day().month(.abbreviated)
        case .numeric: return base.day().month(.twoDigits)
        }
    }

    /// A range of calendar days ("Sep 20 – 26, 2026"), or one day when both
    /// ends are equal.
    static func dayRange(from start: Date, to end: Date, locale: Locale = locale) -> String {
        guard start < end else { return day(start, locale: locale) }
        let style = Date.IntervalFormatStyle(date: .abbreviated, time: .omitted, locale: locale,
                                             calendar: gmtCalendar(locale), timeZone: .gmt)
        return (start..<end).formatted(style)
    }

    /// An hour of the day in the locale clock ("7:00 AM" / "7:00").
    static func hour(_ hour: Int, locale: Locale = locale) -> String {
        let calendar = gmtCalendar(locale)
        let clamped = min(max(hour, 0), 23)
        guard let date = calendar.date(from: DateComponents(year: 2000, month: 1, day: 1, hour: clamped)) else {
            return "\(clamped)"
        }
        return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale,
                                               calendar: calendar, timeZone: .gmt))
    }

    /// "5 minutes ago", "in 2 hours", "yesterday".
    static func relative(_ date: Date, to now: Date = .now, locale: Locale = locale) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: now)
    }

    private static func gmtCalendar(_ locale: Locale) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = .gmt
        return calendar
    }
}

/// A relative time ("5 minutes ago") that refreshes every minute.
struct RelativeTimeText: View {
    let date: Date
    var text: (String) -> Text = { Text(verbatim: $0) }

    var body: some View {
        TimelineView(.everyMinute) { context in
            text(DisplayFormat.relative(date, to: context.date))
        }
    }
}

