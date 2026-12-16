import SwiftUI
import Charts
import Accessibility

// MARK: - Date axis

/// One date axis for every dashboard chart. Ticks name real plotted days, the
/// first and last labels are anchored inward so neither is cut at the card
/// edge, and accessibility text sizes drop to two labels.
enum DashboardChartAxis {
    /// Axis labels stop growing here. Larger labels cover the plot or each
    /// other; the chart's VoiceOver summary carries the same information.
    static let labelSizeLimit: DynamicTypeSize = .xxLarge

    /// The first, middle (non-accessibility sizes only) and last plotted day.
    /// `centered` moves a tick to the middle of a day-wide bar.
    static func ticks(_ dates: [Date], accessibilitySize: Bool, centered: Bool = false) -> [Date] {
        let sorted = Array(Set(dates)).sorted()
        guard let first = sorted.first, let last = sorted.last else { return [] }
        var ticks = [first]
        if !accessibilitySize, sorted.count > 2 {
            let middle = first.addingTimeInterval(last.timeIntervalSince(first) / 2)
            let span = last.timeIntervalSince(first)
            // The middle label is dropped when it would sit too close to an end label.
            if let nearest = sorted.min(by: { abs($0.timeIntervalSince(middle)) < abs($1.timeIntervalSince(middle)) }),
               nearest != first, nearest != last,
               nearest.timeIntervalSince(first) >= span * 0.3, last.timeIntervalSince(nearest) >= span * 0.3 {
                ticks.append(nearest)
            }
        }
        if last != first { ticks.append(last) }
        return centered ? ticks.map { $0.addingTimeInterval(12 * 60 * 60) } : ticks
    }

    static func anchor(index: Int, count: Int) -> UnitPoint {
        if count > 1, index == 0 { return .topLeading }
        if count > 1, index == count - 1 { return .topTrailing }
        return .top
    }
}

/// Dashboard series are calendar days decoded at GMT midnight; `DisplayFormat`
/// formats them in GMT, so the device zone never shows the day before.
func dashboardDateAxis(ticks: [Date], style: DisplayFormat.DayStyle = .short,
                       locale: Locale = DisplayFormat.locale) -> some AxisContent {
    AxisMarks(values: ticks) { value in
        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
            .foregroundStyle(Color.dsHorizonBorder)
        AxisValueLabel(anchor: DashboardChartAxis.anchor(index: value.index, count: value.count)) {
            if let date = value.as(Date.self) {
                Text(verbatim: DisplayFormat.day(date, style: style, locale: locale))
            }
        }
        .foregroundStyle(Color.dsHorizonTextSecondary)
    }
}

// MARK: - VoiceOver

/// A VoiceOver summary and audio-graph descriptor for a dashboard chart.
/// Series names are localized chrome; values are the server's numbers as
/// plotted, never derived.
struct DashboardChartAccessibility: AXChartDescriptorRepresentable {
    struct Series {
        let name: String
        let points: [(date: Date, value: Double)]
    }

    let title: String
    var unit: String?
    let series: [Series]
    var isContinuous = true
    /// Overrides the default "latest value" part of the summary.
    var latestDescription: String?

    func formatValue(_ value: Double) -> String {
        let number = DisplayFormat.number(value)
        guard let unit, !unit.isEmpty else { return number }
        return "\(number) \(unit)"
    }

    /// "Nov 7 to Dec 6, latest 412 kcal" (localized).
    var summary: String {
        let all = series.flatMap(\.points)
        guard let first = all.map(\.date).min(), let last = all.map(\.date).max() else { return "" }
        let latest = latestDescription ?? series.first?.points.max(by: { $0.date < $1.date }).map { formatValue($0.value) } ?? ""
        return String(localized: "\(DisplayFormat.day(first, style: .short)) to \(DisplayFormat.day(last, style: .short)), latest \(latest)",
                      comment: "VoiceOver chart summary: first date, last date, latest value")
    }

    func makeChartDescriptor() -> AXChartDescriptor {
        let all = series.flatMap(\.points)
        let times = all.map { $0.date.timeIntervalSince1970 }
        let values = all.map(\.value)
        let minTime = times.min() ?? 0
        let maxTime = max(times.max() ?? 1, minTime + 1)
        let minValue = min(values.min() ?? 0, 0)
        let maxValue = max(values.max() ?? 1, minValue + 1)
        let xAxis = AXNumericDataAxisDescriptor(
            title: String(localized: "Date"), range: minTime...maxTime, gridlinePositions: []
        ) { DisplayFormat.day(Date(timeIntervalSince1970: $0), style: .short) }
        let yAxis = AXNumericDataAxisDescriptor(
            title: unit.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Value"),
            range: minValue...maxValue, gridlinePositions: []
        ) { formatValue($0) }
        let descriptors = series.map { item in
            AXDataSeriesDescriptor(
                name: item.name, isContinuous: isContinuous,
                dataPoints: item.points.map { AXDataPoint(x: $0.date.timeIntervalSince1970, y: $0.value) }
            )
        }
        return AXChartDescriptor(title: title, summary: summary, xAxis: xAxis, yAxis: yAxis,
                                 additionalAxes: [], series: descriptors)
    }
}

extension View {
    /// Names the y-axis unit when the server provides one.
    @ViewBuilder
    func dashboardYAxisUnit(_ unit: String?) -> some View {
        if let unit, !unit.trimmingCharacters(in: .whitespaces).isEmpty {
            chartYAxisLabel(position: .topLeading, alignment: .leading) {
                Text(verbatim: unit)
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
            }
        } else {
            self
        }
    }

    /// Presents a chart as one VoiceOver element: its title, a summary of
    /// the plotted range, and an audio graph with localized series names.
    func dashboardChartAccessibility(_ chart: DashboardChartAccessibility) -> some View {
        self
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: chart.title))
            .accessibilityValue(Text(verbatim: chart.summary))
            .accessibilityChartDescriptor(chart)
    }
}

/// Sleep stage keys used by the chart data. Names come from the server
/// catalog; the app's own strings are only a fallback.
enum SleepStageName {
    static func localized(_ stage: String, store: MetricNameStore = .shared) -> String {
        if let id = SleepStageMetric.id(for: stage), let name = store.name(for: id, preferShort: true) {
            return name
        }
        return fallback(stage)
    }

    static func fallback(_ stage: String) -> String {
        switch stage {
        case "Deep": String(localized: "Deep")
        case "Core": String(localized: "Core")
        case "REM": String(localized: "REM")
        case SleepNight.unspecifiedStage: String(localized: "Unspecified sleep")
        case "Awake": String(localized: "Awake")
        default: stage
        }
    }

    /// One audio-graph series per stage, in stack order.
    static func series(_ points: [(date: Date, stage: String, hours: Double)]) -> [DashboardChartAccessibility.Series] {
        var order: [String] = []
        var grouped: [String: [(date: Date, value: Double)]] = [:]
        for point in points {
            if grouped[point.stage] == nil { order.append(point.stage) }
            grouped[point.stage, default: []].append((point.date, point.hours))
        }
        return order.map { .init(name: localized($0), points: grouped[$0] ?? []) }
    }
}
