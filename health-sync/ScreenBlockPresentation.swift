import SwiftUI

/// Pure presentation rules for server-driven blocks (no layout): what is
/// rendered, which icon/color a key maps to, when a date or the
/// "preliminary" badge shows. Kept separate so it can be unit tested.
enum ScreenBlockPresentation {
    /// What `ScreenContentView` draws, in order: the hero ring when valid,
    /// then every renderable body block. `.unsupported` is never listed.
    static func renderedBlocks(_ response: ScreenResponse) -> [ScreenBlock] {
        var out: [ScreenBlock] = []
        if let hero = response.hero, hero.isRenderable { out.append(hero) }
        out.append(contentsOf: response.renderableBlocks)
        return out
    }

    static func renderedIDs(_ response: ScreenResponse) -> [String] {
        renderedBlocks(response).map(\.id)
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
        case .text: "text"
        case .stat: "stat"
        case .callout: "callout"
        case .tileGrid: "tile_grid"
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
        case .safety: return "checkmark.shield.fill"
        case .trendUp: return "chart.line.uptrend.xyaxis"
        case .calendar: return "calendar"
        case .stack: return "square.stack.fill"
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
