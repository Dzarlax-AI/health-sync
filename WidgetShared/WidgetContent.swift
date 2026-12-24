import Foundation

/// The answer of `GET /api/screens/widget`: the server decides what the widget
/// says and in which order, the widget draws it and computes nothing.
nonisolated struct WidgetContent: Equatable, Sendable {
    struct Value: Equatable, Sendable, Identifiable {
        let id: String
        let title: String
        let text: String
        /// 0...1, nil when there is no arc to draw.
        let fraction: Double?
        let caption: String?
        /// YYYY-MM-DD the value belongs to.
        let asOf: String?
        /// "12k" for a place where `text` would be too small to read.
        var short: String? = nil
    }

    let date: String
    let generatedAt: Date?
    let values: [Value]
    /// The conclusion of the day, absent when the server has none.
    let conclusion: String?
    /// What happened and what to do today, under the conclusion.
    let detail: String?

    /// What the server answered instead of content.
    enum Reply: Equatable, Sendable {
        case content(WidgetContent)
        /// The screen is off for this profile.
        case off
        case unreadable
    }

    static func reply(_ data: Data) -> Reply {
        guard let screen = try? JSONDecoder().decode(Screen.self, from: data) else { return .unreadable }
        guard screen.enabled else { return .off }
        let rows = [screen.hero].compactMap(\.self) + (screen.blocks ?? [])
        let values = rows.flatMap { $0.ring_row?.items ?? [] }.compactMap { item -> Value? in
            guard let id = item.id, let title = item.title, let text = item.value_text, !text.isEmpty else { return nil }
            return Value(id: id, title: title, text: text, fraction: item.fraction.map { min(1, max(0, $0)) },
                         caption: item.caption.flatMap { $0.isEmpty ? nil : $0 }, asOf: item.as_of,
                         short: item.value_short_text.flatMap { $0.isEmpty ? nil : $0 })
        }
        guard !values.isEmpty, let date = screen.date else { return .unreadable }
        let callout = screen.blocks?.lazy.compactMap(\.callout).first { $0.title?.isEmpty == false }
        return .content(WidgetContent(date: date, generatedAt: screen.generated_at.flatMap { try? Date($0, strategy: .iso8601) },
                                      values: values, conclusion: callout?.title, detail: callout?.body.flatMap { $0.isEmpty ? nil : $0 }))
    }

    init(date: String, generatedAt: Date?, values: [Value], conclusion: String?, detail: String? = nil) {
        self.date = date; self.generatedAt = generatedAt; self.values = values; self.conclusion = conclusion; self.detail = detail
    }

    init?(response data: Data) {
        guard case .content(let content) = Self.reply(data) else { return nil }
        self = content
    }

    /// The same answer on a later day, when no new one has come: every value
    /// gets its date and the conclusion of the old day is not shown as today's.
    func shown(on now: Date, calendar: Calendar = .current, locale: Locale = .current) -> WidgetContent {
        // The server's dates are Gregorian, whatever calendar the person uses.
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let today = Self.day(now, gregorian)
        guard date < today else { return self }
        // A bare time of day would read as today.
        return WidgetContent(date: date, generatedAt: nil, values: values.map { value in
            guard let asOf = value.asOf, asOf < today, let day = Self.date(asOf, gregorian) else { return value }
            var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            style = style.day().month(.wide)
            return Value(id: value.id, title: value.title, text: value.text, fraction: value.fraction,
                         caption: day.formatted(style), asOf: asOf, short: value.short)
        }, conclusion: nil)
    }

    /// The chosen value first, the others behind it in the order of the server,
    /// so no value appears twice. Without the chosen one the order stays.
    func leading(with metric: WidgetMetric) -> WidgetContent {
        guard let lead = values.first(where: { $0.id == metric.rawValue }) else { return self }
        return WidgetContent(date: date, generatedAt: generatedAt, values: [lead] + values.filter { $0.id != lead.id }, conclusion: conclusion, detail: detail)
    }

    private static func day(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func date(_ day: String, _ calendar: Calendar) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    private struct Screen: Decodable {
        let enabled: Bool
        let date: String?
        let generated_at: String?
        let hero: Block?
        let blocks: [Block]?
    }
    private struct Block: Decodable {
        let ring_row: Row?
        let callout: Callout?
    }
    private struct Row: Decodable { let items: [Item] }
    private struct Callout: Decodable { let title, body: String? }
    private struct Item: Decodable {
        let id, title, value_text, value_short_text, caption, as_of: String?
        let fraction: Double?
    }

    /// Shown in the widget gallery, before any answer of the server.
    static let sample = WidgetContent(date: "9999-12-31", generatedAt: nil, values: [
        Value(id: "energy", title: WidgetText.string("Energy"), text: "64", fraction: 0.64, caption: nil, asOf: nil),
        Value(id: "recovery", title: WidgetText.string("Recovery"), text: "78", fraction: 0.78, caption: nil, asOf: nil),
        Value(id: "sleep", title: WidgetText.string("Sleep"), text: "7:20", fraction: nil, caption: nil, asOf: nil),
        Value(id: "steps", title: WidgetText.string("Steps"), text: 8412.formatted(), fraction: nil, caption: nil, asOf: nil),
        Value(id: "exercise", title: WidgetText.string("Exercise minutes"), text: "42", fraction: nil, caption: nil, asOf: nil),
    ], conclusion: WidgetText.string("A comfortable pace today"), detail: WidgetText.string("You slept almost as usual. An ordinary day suits you."))
}

/// Texts of the widget itself live in their own table, which both the app and
/// the widget carry.
nonisolated enum WidgetText {
    static func string(_ key: String.LocalizationValue) -> String { String(localized: key, table: "Widget") }
}
