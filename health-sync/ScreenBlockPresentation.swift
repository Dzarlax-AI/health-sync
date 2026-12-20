import SwiftUI

/// Pure presentation rules for server-driven blocks (no layout): what is
/// rendered, which icon/color a key maps to, when a date or the
/// "preliminary" badge shows. Kept separate so it can be unit tested.
enum ScreenBlockPresentation {
    /// Draw the hero and the renderable body, optionally leading with
    /// Today's updating status above an inline detail.
    static func renderedBlocks(_ response: ScreenResponse, statusFirst: Bool = false) -> [ScreenBlock] {
        var out: [ScreenBlock] = []
        if let hero = response.hero, hero.isRenderable { out.append(hero) }
        let promoted = energyVerdict(response)?.common.id ?? steadyHeadline(response)?.common.id
        out.append(contentsOf: response.renderableBlocks.filter { $0.id != promoted })
        // The inline Today pane can be several pages tall inside the hero.
        if statusFirst, let index = out.firstIndex(where: { $0.id == "today.verdict" }) {
            let status = out.remove(at: index)
            out.insert(status, at: 0)
        }
        return out
    }

    static func inlineDetailIndex(in blocks: [ScreenBlock]) -> Int? {
        blocks.firstIndex {
            if case .ringRow = $0 { return true }
            return false
        }
    }

    /// "No noticeable changes" above a list where nothing changed says the same
    /// twice: the list takes it as its own title.
    static func steadyHeadline(_ response: ScreenResponse) -> ScreenCalloutBlock? {
        guard case .callout(let headline) = response.renderableBlocks.first(where: { $0.id == "trends.headline" }),
              headline.navigation == nil, headline.action == nil, headline.common.navigation == nil,
              headline.common.action == nil, headline.lines.isEmpty, headline.badge == nil, headline.note == nil,
              headline.common.state == .ready, headline.common.asOf == nil,
              response.renderableBlocks.contains(where: {
                  guard case .comparison(let block) = $0 else { return false }
                  let groups = comparisonGroups(block.rows)
                  return groups.cards.isEmpty && !groups.steady.isEmpty
              }) else { return nil }
        return headline
    }

    /// Only a plain verdict can move into the hero. Rich or linked callouts
    /// must keep their normal renderer and navigation targets.
    static func energyVerdict(_ response: ScreenResponse) -> ScreenCalloutBlock? {
        guard response.explanation?.key == "energy",
              case .callout(let verdict) = response.renderableBlocks.first(where: { $0.id == "energy.verdict" }),
              verdict.navigation == nil, verdict.action == nil, verdict.common.navigation == nil,
              verdict.common.action == nil, verdict.lines.isEmpty, verdict.badge == nil,
              verdict.note == nil, verdict.common.title == nil,
              verdict.common.state == .ready, verdict.common.asOf == nil else { return nil }
        return verdict
    }

    static func renderedIDs(_ response: ScreenResponse) -> [String] {
        renderedBlocks(response).map(\.id)
    }

    nonisolated static func listDisclosureTitle(_ block: ScreenListBlock) -> String? {
        block.collapsed ? block.common.title : nil
    }

    /// Block type name, as on the wire.
    static func kind(_ block: ScreenBlock) -> String {
        switch block {
        case .ring: "ring"
        case .valueCards: "value_cards"
        case .breakdown: "breakdown"
        case .chartStacked: "chart_stacked"
        case .list: "list"
        case .insightSlot: "insight_slot"
        case .ringRow: "ring_row"
        case .chartLine: "chart_line"
        case .chartBar: "chart_bar"
        case .metricSeries: "metric_series"
        case .text: "text"
        case .stat: "stat"
        case .callout: "callout"
        case .tileGrid: "tile_grid"
        case .comparison: "comparison"
        case .unsupported: "unsupported"
        }
    }

    static func symbol(_ icon: ScreenIcon?) -> String? {
        guard let icon else { return nil }
        switch icon {
        case .moon: return "moon.stars.fill"
        case .wake: return "sunrise.fill"
        case .gauge: return "gauge.with.dots.needle.50percent"
        case .watch: return "applewatch"
        case .ring: return "circle.dashed" // as SleepView.sourceIcon
        case .phone: return "iphone"
        case .heart: return "heart.fill"
        case .activity: return "figure.run"
        case .leaf: return "leaf.fill"
        case .energy: return "battery.75percent"
        case .thermometer: return "thermometer.medium"
        case .lungs: return "lungs.fill"
        case .bolt: return "bolt.fill"
        case .walk: return "figure.walk"
        case .waveform: return "waveform.path.ecg"
        case .drop: return "drop.fill"
        case .bed: return "bed.double.fill"
        case .safety: return "cross.case" // TodayFindingLink
        case .trendUp: return "chart.line.uptrend.xyaxis" // TodayFindingLink
        case .calendar: return "calendar"
        case .stack: return "square.stack.3d.up" // TodayFindingLink
        }
    }

    static func stageColor(_ stage: ScreenStage) -> Color {
        switch stage {
        case .deep: .dsSleep
        case .core: .dsSleepStageCore
        case .rem: .dsCardio
        case .unspecified: .dsSleepUnspecified
        case .awake: .dsSleepStageAwake
        case .other: .dsTextTertiary
        }
    }

    static func toneColor(_ tone: ScreenTone) -> Color {
        switch tone {
        case .positive: .dsGood
        case .negative: .dsDanger
        case .warning: .dsWarn
        case .info: .dsCardio
        case .neutral: .dsHorizonAccent
        }
    }

    /// The short date to show for a block or row `as_of`: only when it is
    /// readable and differs from the screen's own date.
    static func asOfText(_ asOf: String?, screenDate: String?) -> String? {
        LatestDating.shortDate(asOf, today: screenDate)
    }

    /// The tile's date, unless its state line already names that day
    /// («данные за 17 дек» / «17 дек.»).
    /// The state is in the content language, which may differ from the app's.
    static func tileAsOfText(_ tile: ScreenTile, screenDate: String?, lang: String?) -> String? {
        guard let date = asOfText(tile.asOf, screenDate: screenDate) else { return nil }
        let content = lang.flatMap {
            LatestDating.shortDate(tile.asOf, today: screenDate, locale: DisplayFormat.formattingLocale(for: Locale(identifier: $0)))
        }
        let named = [date, content].compactMap { $0 }.contains {
            let day = $0.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            return tile.stateText?.localizedCaseInsensitiveContains(day) == true
        }
        return named ? nil : date
    }

    /// The quiet «preliminary» caption, only for a preliminary block and
    /// only when the screen supplies the text.
    static func preliminaryText(state: ScreenState, labels: ScreenLabels?) -> String? {
        guard state == .preliminary, let text = labels?.preliminary, !text.isEmpty else { return nil }
        return text
    }

    /// Segments with a positive amount, in server order (zero-width bands
    /// would draw nothing but still count as legend rows, so legend uses all).
    static func fractions(_ segments: [ScreenSegment]) -> [Double] {
        let total = segments.map(\.value).reduce(0, +)
        guard total > 0 else { return segments.map { _ in 0 } }
        return segments.map { $0.value / total }
    }

    /// Axis label for the chart unit (client chrome); nil for an unknown unit.
    static func unitLabel(_ unit: ScreenUnit) -> String? {
        switch unit {
        case .hours: String(localized: "Hours")
        case .minutes: String(localized: "Minutes")
        // Catalog v2 units are formatted by the v2 chart views.
        default: nil
        }
    }

    struct ChartMark: Equatable, Identifiable {
        let date: Date
        let stage: String
        let value: Double
        var id: String { "\(stage)|\(date.timeIntervalSince1970)" }
    }

    /// Flattened stacked-bar marks: points in order, series in the block's
    /// stack order. A missing stage key is a gap and produces no mark; a
    /// point with an unreadable date is skipped.
    static func chartMarks(_ block: ScreenChartStackedBlock) -> [ChartMark] {
        let series = uniqueSeries(block)
        return block.points.flatMap { point -> [ChartMark] in
            guard let date = DisplayFormat.isoDay(point.date) else { return [] }
            let marks = series.compactMap { s in
                point.values[s.stage].map { ChartMark(date: date, stage: s.stage, value: $0) }
            }
            // A night whose stack does not add up to a finite height is skipped.
            let total = marks.reduce(0.0) { $0 + $1.value }
            return total.isFinite ? marks : []
        }
    }

    /// VoiceOver text of a stacked chart: the server label, else the text of
    /// the latest point, else the title.
    static func chartAccessibilityLabel(_ block: ScreenChartStackedBlock) -> String {
        if let label = block.accessibilityLabel, !label.isEmpty { return label }
        let latest = block.points.max { $0.date < $1.date }
        if let text = latest?.text, !text.isEmpty { return text }
        return block.common.title ?? ""
    }

    /// Series with unique stage keys, in order (a repeated key is dropped).
    static func uniqueSeries(_ block: ScreenChartStackedBlock) -> [ScreenChartSeries] {
        var seen = Set<String>()
        return block.series.filter { seen.insert($0.stage).inserted }
    }
}

// MARK: - Catalog v2

extension ScreenBlockPresentation {
    // MARK: Colors and tones

    /// Neutral series colors, used when a token is unknown or missing: the
    /// first series takes the accent, the following ones stay quiet and apart.
    static func neutralSeriesColor(index: Int) -> Color {
        switch index {
        case 0: .dsHorizonAccent
        case 1: .dsHorizonTextSecondary
        default: .dsHorizonBorder
        }
    }

    /// A design-system token key to its color. Hex values never come from the
    /// server; an unknown token is neutral.
    static func chartColor(token: String?, index: Int = 0) -> Color {
        guard let token, let known = DashboardChartColor.Token(rawValue: token.lowercased()) else {
            return neutralSeriesColor(index: index)
        }
        return DashboardChartColor.color(for: known)
    }

    /// Readable text color for a tone (value, state and badge text).
    static func toneTextColor(_ tone: ScreenTone) -> Color {
        switch tone {
        case .positive: .dsGoodText
        case .negative: .dsDangerText
        case .warning: .dsWarnText
        case .info: .dsCardio
        case .neutral: .dsHorizonTextSecondary
        }
    }

    /// Tone of a monitor tile. A deviation is amber (never red) or green,
    /// everything else is neutral: the same rule as `TodayMonitorTile.tone`.
    static func tileTone(_ tone: ScreenTone?) -> TodayMonitorTone {
        switch tone {
        case .positive: .favorable
        case .warning, .negative: .adverse
        case .info, .neutral, nil: .neutral
        }
    }

    /// The ring gradient of a ring item: by the ids the native hero uses.
    static func ringAppearance(id: String) -> DomainAppearance {
        switch id {
        case "energy": .energy
        case "sleep": .sleep
        case "cardio": .cardio
        case "activity": .activity
        default: .recovery // recovery, readiness and anything new
        }
    }

    /// Caption color under a ring: plain for neutral, tone text otherwise.
    static func ringCaptionColor(_ tone: ScreenTone) -> Color {
        tone == .neutral ? .dsHorizonTextSecondary : toneTextColor(tone)
    }

    /// Value text color of a card or row; nil keeps the default text color.
    static func valueColor(_ tone: ScreenTone?) -> Color? {
        guard let tone, tone != .neutral else { return nil }
        return toneTextColor(tone)
    }

    // MARK: Icons and trends

    /// Arrow of a KPI card trend, as in the section detail; flat has none.
    static func trendSymbol(_ trend: ScreenTrend?) -> String? {
        switch trend {
        case .up: "arrow.up.right"
        case .down: "arrow.down.right"
        case .flat, nil: nil
        }
    }

    /// A trend arrow replaces the card icon (as `SectionDetailView.kpiBlock`);
    /// without a direction the icon stays.
    static func cardSymbol(icon: ScreenIcon?, trend: ScreenTrend?) -> String? {
        trendSymbol(trend) ?? symbol(icon)
    }

    // MARK: Tile geometry

    /// Position on a 0...1 track of the personal range and the value. The
    /// range is the middle half of the track; a value far outside pins to an
    /// end. The same rule as `TodayMonitorTile.rangePosition`.
    nonisolated static func rangeBar(low: Double, high: Double, value: Double) -> (low: Double, high: Double, dot: Double)? {
        guard value.isFinite, low.isFinite, high.isFinite, high >= low else { return nil }
        let span = max(high - low, max(abs(high), 1) * 0.02)
        let start = low - span / 2, end = high + span / 2
        let position = { (v: Double) in min(1, max(0, (v - start) / (end - start))) }
        return (position(low), position(high), position(value))
    }

    nonisolated static func rangeBar(_ range: ScreenTileRange?) -> (low: Double, high: Double, dot: Double)? {
        guard let range else { return nil }
        return rangeBar(low: range.low, high: range.high, value: range.value)
    }

    /// "Range · note", as the native tile joins them.
    static func tileNote(_ tile: ScreenTile) -> String? {
        let parts = [tile.rangeText, tile.note].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// VoiceOver text of a tile: the strings the server sent, in reading order.
    static func tileAccessibilityText(_ tile: ScreenTile) -> String {
        [tile.title, tile.valueText, tile.stateText, tile.rangeText, tile.note]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// VoiceOver text of a comparison row: the strings the server sent, in reading order.
    static func comparisonAccessibilityText(_ row: ScreenComparisonRow) -> String {
        func labelled(_ label: String?, _ text: String?) -> String? {
            guard let text, !text.isEmpty else { return nil }
            guard let label, !label.isEmpty else { return text }
            return "\(label) \(text)"
        }
        return [row.label, labelled(row.valueLabel, row.valueText), labelled(row.baselineLabel, row.baselineText),
                labelled(row.changeLabel, row.changeText), row.statusText, row.coverageText]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Rows without a noticeable change share one compact group under the
    /// server's own status text; everything else keeps its card and order.
    static func comparisonGroups(_ rows: [ScreenComparisonRow]) -> (cards: [ScreenComparisonRow], steady: [ScreenComparisonRow]) {
        guard let title = rows.first(where: { $0.status == .stable && $0.statusKnown })?.statusText else { return (rows, []) }
        let isSteady = { (row: ScreenComparisonRow) in
            row.status == .stable && row.statusKnown && row.statusText == title && row.valueText != nil
        }
        let steady = rows.filter(isSteady)
        guard steady.count > 1 else { return (rows, []) }
        return (rows.filter { !isSteady($0) }, steady)
    }

    /// Day coverage matters only when days are missing.
    static func visibleCoverage(_ row: ScreenComparisonRow) -> String? {
        if let days = row.days, let withData = row.daysWithData, withData >= days { return nil }
        return row.coverageText
    }

    /// Status capsule colour: the row's tone, neutral when the server sent none.
    static func comparisonColor(_ row: ScreenComparisonRow) -> Color { toneColor(row.tone) }

    /// VoiceOver value of a ring item.
    static func ringAccessibilityValue(_ item: ScreenRingItem) -> String {
        [item.valueText, item.caption].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    // MARK: Axis labels

    /// The locale of client-formatted axis dates and numbers: the screen's
    /// own language (`ru`, `en`, `sr`), else the app locale. Serbian is Latin,
    /// as the app's catalog.
    static func axisLocale(lang: String?) -> Locale {
        guard let lang, !lang.isEmpty, Locale.LanguageCode(lang).isISOLanguage else { return DisplayFormat.locale }
        return DisplayFormat.formattingLocale(for: Locale(identifier: lang))
    }

    /// Axis label for a value in the chart unit (client chrome only). An
    /// unknown unit is a plain number.
    static func axisLabel(_ value: Double, unit: ScreenUnit, locale: Locale = DisplayFormat.locale) -> String {
        guard value.isFinite else { return "" }
        func fixed(_ digits: Int) -> String {
            value.formatted(.number.precision(.fractionLength(0...digits)).locale(locale))
        }
        switch unit {
        case .hours, .km: return fixed(1)
        case .percent: return fixed(0) + "%"
        case .celsius: return fixed(1) + "°"
        case .minutes, .score, .bpm, .ms, .count, .kcal, .steps: return fixed(0)
        case .number, .unknown: return DisplayFormat.number(value, locale: locale)
        }
    }

    // MARK: Value charts (line and bar)

    struct ValueMark: Equatable, Identifiable {
        let series: String
        let date: Date
        let value: Double
        /// Index of the unbroken run of this series the mark belongs to.
        /// A missing value ends a run: the line never bridges a gap.
        let run: Int
        var id: String { "\(series)|\(date.timeIntervalSince1970)" }
        var segment: String { "\(series)#\(run)" }
    }

    /// Series with unique ids, in order (a repeated id is dropped).
    static func uniqueSeries(_ block: ScreenValueChartBlock) -> [ScreenValueSeries] {
        var seen = Set<String>()
        return block.series.filter { seen.insert($0.id).inserted }
    }

    /// Series color: its token, else a neutral by position.
    static func seriesColor(_ series: [ScreenValueSeries], at index: Int) -> Color {
        chartColor(token: series[index].colorToken, index: index)
    }

    /// Marks in date order, series in the block's order inside one point. A
    /// missing, non-finite or unknown-series value draws nothing (a gap,
    /// never zero); a point with an unreadable date is skipped.
    static func valueMarks(_ block: ScreenValueChartBlock) -> [ValueMark] {
        let series = uniqueSeries(block)
        let dated = block.points.compactMap { point -> (Date, ScreenValuePoint)? in
            DisplayFormat.isoDay(point.date).map { ($0, point) }
        }.sorted { $0.0 < $1.0 }
        var run = Dictionary(uniqueKeysWithValues: series.map { ($0.id, 0) })
        var open = Set<String>()
        var lastDate: [String: Date] = [:]
        var marks: [ValueMark] = []
        for (date, point) in dated {
            for s in series {
                if let v = point.values[s.id], v.isFinite {
                    // A missing calendar day is a gap by contract: the run ends.
                    if open.contains(s.id), let last = lastDate[s.id], date.timeIntervalSince(last) > 1.5 * 86_400 {
                        run[s.id, default: 0] += 1
                    }
                    lastDate[s.id] = date
                    open.insert(s.id)
                    marks.append(ValueMark(series: s.id, date: date, value: v, run: run[s.id] ?? 0))
                } else if open.remove(s.id) != nil {
                    run[s.id, default: 0] += 1
                }
            }
        }
        return marks
    }

    /// Run index per date for one series' dates: a new run starts where two
    /// consecutive dates are more than one calendar day apart.
    static func segmentIDs(_ dates: [Date]) -> [Int] {
        var ids: [Int] = []
        var run = 0
        var previous: Date?
        for date in dates.sorted() {
            if let p = previous, date.timeIntervalSince(p) > 1.5 * 86_400 { run += 1 }
            ids.append(run)
            previous = date
        }
        return ids
    }

    /// X domain for line charts: the date span padded by half a day on each
    /// side so edge points are not clipped by the plot edge.
    static func paddedDateDomain(_ dates: [Date]) -> ClosedRange<Date>? {
        guard let first = dates.min(), let last = dates.max() else { return nil }
        return first.addingTimeInterval(-43_200)...last.addingTimeInterval(43_200)
    }

    /// Marks that stand alone in their run (a line cannot show them, so they
    /// get a dot).
    static func isolatedMarks(_ marks: [ValueMark]) -> [ValueMark] {
        var counts: [String: Int] = [:]
        for m in marks { counts[m.segment, default: 0] += 1 }
        return marks.filter { counts[$0.segment] == 1 }
    }

    /// The y domain to plot, or nil for the chart's own scale. The server
    /// bounds win; an observed value outside them still widens the scale.
    static func valueDomain(_ block: ScreenValueChartBlock, isBar: Bool) -> ClosedRange<Double>? {
        let marks = valueMarks(block)
        var values = marks.map(\.value)
        if let band = block.band, band.low.isFinite, band.high.isFinite { values += [band.low, band.high] }
        guard let lowest = values.min(), let highest = values.max() else { return nil }
        let hintMin = block.axis?.min.flatMap { $0.isFinite ? $0 : nil }
        let hintMax = block.axis?.max.flatMap { $0.isFinite ? $0 : nil }
        if isBar {
            guard hintMin != nil || hintMax != nil else { return nil }
            var top = highest
            if block.stacked {
                var totals: [Date: Double] = [:]
                for m in marks { totals[m.date, default: 0] += max(m.value, 0) }
                top = max(totals.values.max() ?? highest, highest)
            }
            let lower = min(hintMin ?? min(0, lowest), lowest)
            let upper = max(hintMax ?? top, top)
            return lower < upper ? lower...upper : lower...(lower + 1)
        }
        let hint = DashboardChartScale.AxisHint(min: hintMin, max: hintMax)
        guard var domain = DashboardChartScale.domain(for: "", values: values, isBar: false, axis: hint) else { return nil }
        if let hintMin { domain = (lowest < hintMin ? floor(lowest) : hintMin)...domain.upperBound }
        if let hintMax { domain = domain.lowerBound...(highest > hintMax ? ceil(highest) : hintMax) }
        return domain.lowerBound < domain.upperBound ? domain : nil
    }

    /// VoiceOver text of a line or bar chart: the server label, else the text
    /// of the newest point, else the caption, else the title.
    static func valueChartAccessibilityLabel(_ block: ScreenValueChartBlock) -> String {
        if let label = block.accessibilityLabel, !label.isEmpty { return label }
        let latest = block.points.max { $0.date < $1.date }
        if let text = latest?.text, !text.isEmpty { return text }
        if let caption = block.caption, !caption.isEmpty { return caption }
        return block.common.title ?? ""
    }

    // MARK: Text, range control

    /// Paragraphs to draw: the non-empty ones, verbatim.
    static func paragraphs(_ block: ScreenTextBlock) -> [String] {
        block.paragraphs.filter { !$0.isEmpty }
    }

    /// Where the range control goes: right under a hero, else on top.
    static func rangeControlIndex(_ response: ScreenResponse) -> Int {
        response.hasRenderableHero ? 1 : 0
    }

    /// The short label of a period option ("7d"). The usual options reuse the
    /// existing localized keys.
    static func rangeLabel(_ days: Int) -> String {
        switch days {
        case 7: String(localized: "7d")
        case 30: String(localized: "30d")
        case 90: String(localized: "90d")
        default: String(localized: "\(days)d", comment: "Period option, days")
        }
    }
}
