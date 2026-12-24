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
        /// The server's words about a value of today: "as usual".
        var state: String? = nil
        var tone: Tone? = nil
        var note: String? = nil
        var range: Range? = nil

        /// For VoiceOver: everything that is written or drawn beside the title.
        var spoken: String { [text, state, caption, note].compactMap(\.self).joined(separator: ", ") }
    }

    enum Tone: String, Sendable { case warning, positive }

    /// Where the value stands against the usual range of the person.
    struct Range: Equatable, Sendable, Decodable {
        let low, high, value: Double

        /// 0...1 on a scale whose middle half is the usual range.
        var position: Double {
            guard high > low else { return value > high ? 1 : value < low ? 0 : 0.5 }
            return min(1, max(0, 0.25 + (value - low) / (high - low) / 2))
        }
    }

    let date: String
    let generatedAt: Date?
    let values: [Value]
    /// Load, pulse, HRV and SpO2. Only the watch shows them, so they are kept
    /// apart: the widget of the iPhone lists everything in `values`.
    let tiles: [Value]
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
        let tiles = (screen.blocks ?? []).flatMap { $0.tile_grid?.tiles ?? [] }.compactMap { tile(from: $0, date: date) }
        let callout = screen.blocks?.lazy.compactMap(\.callout).first { $0.title?.isEmpty == false }
        return .content(WidgetContent(date: date, generatedAt: screen.generated_at.flatMap { try? Date($0, strategy: .iso8601) },
                                      values: values, tiles: tiles, conclusion: callout?.title, detail: callout?.body.flatMap { $0.isEmpty ? nil : $0 }))
    }

    private static func tile(from item: Tile, date: String) -> Value? {
        guard let id = item.id, let title = item.title, let text = item.value_text, !text.isEmpty else { return nil }
        func filled(_ text: String?) -> String? { text.flatMap { $0.isEmpty ? nil : $0 } }
        var value = Value(id: id, title: title, text: text, fraction: item.fraction.map { min(1, max(0, $0)) },
                          caption: nil, asOf: item.as_of, short: filled(item.value_short_text))
        if let asOf = item.as_of, asOf < date {
            // The server's words about another day are its date; its note may still
            // be about today: repeated low oxygen readings.
            return Value(id: id, title: title, text: text, fraction: value.fraction, caption: filled(item.state_text), asOf: asOf, short: value.short,
                         note: filled(item.note))
        }
        value.state = filled(item.state_text)
        value.tone = item.tone.flatMap(Tone.init)
        value.note = filled(item.note)
        value.range = item.range
        return value
    }

    init(date: String, generatedAt: Date?, values: [Value], tiles: [Value] = [], conclusion: String?, detail: String? = nil) {
        self.date = date; self.generatedAt = generatedAt; self.values = values; self.tiles = tiles; self.conclusion = conclusion; self.detail = detail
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
        // What was said about a value of the old day is not said about it now.
        func dated(_ value: Value) -> Value {
            guard let asOf = value.asOf, asOf < today, let day = Self.date(asOf, gregorian) else {
                return Value(id: value.id, title: value.title, text: value.text, fraction: value.fraction,
                             caption: value.caption, asOf: value.asOf, short: value.short)
            }
            var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            style = style.day().month(.wide)
            return Value(id: value.id, title: value.title, text: value.text, fraction: value.fraction,
                         caption: day.formatted(style), asOf: asOf, short: value.short)
        }
        return WidgetContent(date: date, generatedAt: nil, values: values.map(dated), tiles: tiles.map(dated), conclusion: nil)
    }

    /// The chosen value first, the others behind it in the order of the server,
    /// so no value appears twice. Without the chosen one the order stays.
    func leading(with metric: WidgetMetric) -> WidgetContent {
        guard let lead = values.first(where: { $0.id == metric.rawValue }) else { return self }
        return WidgetContent(date: date, generatedAt: generatedAt, values: [lead] + values.filter { $0.id != lead.id }, tiles: tiles, conclusion: conclusion, detail: detail)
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
        let tile_grid: Tiles?

        private enum CodingKeys: CodingKey { case ring_row, callout, tile_grid }

        init(from decoder: any Decoder) throws {
            let block = try decoder.container(keyedBy: CodingKeys.self)
            ring_row = try block.decodeIfPresent(Row.self, forKey: .ring_row)
            callout = try block.decodeIfPresent(Callout.self, forKey: .callout)
            // Unreadable numbers of the watch must not empty the widget of the iPhone.
            tile_grid = try? block.decodeIfPresent(Tiles.self, forKey: .tile_grid)
        }
    }
    private struct Row: Decodable { let items: [Item] }
    private struct Tiles: Decodable { let tiles: [Tile] }
    private struct Tile: Decodable {
        let id, title, value_text, value_short_text, state_text, tone, note, as_of: String?
        let fraction: Double?
        let range: Range?
    }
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
    ], tiles: [
        Value(id: "load", title: WidgetText.string("Load"), text: "80%", fraction: 0.8, caption: nil, asOf: nil),
        Value(id: "resting_hr", title: WidgetText.string("Heart rate during sleep"), text: "54", fraction: nil, caption: nil, asOf: nil, state: WidgetText.string("as usual")),
        Value(id: "hrv", title: WidgetText.string("HRV during sleep"), text: "48", fraction: nil, caption: nil, asOf: nil, state: WidgetText.string("as usual")),
        Value(id: "spo2", title: "SpO₂", text: "97%", fraction: nil, caption: nil, asOf: nil, state: WidgetText.string("as usual")),
    ], conclusion: WidgetText.string("A comfortable pace today"), detail: WidgetText.string("You slept almost as usual. An ordinary day suits you."))
}

/// Texts of the widget itself live in their own table, which both the app and
/// the widget carry.
nonisolated enum WidgetText {
    static func string(_ key: String.LocalizationValue) -> String { String(localized: key, table: "Widget") }
}
