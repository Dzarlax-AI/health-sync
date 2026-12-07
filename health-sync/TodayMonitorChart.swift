import SwiftUI

/// What a Today monitor tile opens: the two-week view of its measure.
enum TodayMonitorDestination: Equatable {
    /// The metric detail screen for this catalog id.
    case metric(String)
    /// The Sleep tab (the tile's duration is a night, not a daily metric).
    case sleep
}

/// Everything the metric detail screen needs to present one monitor tile:
/// the current value, the personal usual range as a chart band, and the
/// explanation.
struct MonitorChartContext: Equatable {
    static let days = 14

    /// The tile key, which names the monitor's own series on the server.
    let key: String
    let label: String
    let valueText: String
    let stateLabel: String
    let rangeText: String?
    /// The usual range drawn behind the line; nil when it cannot be compared
    /// with the plotted metric or the server sent none.
    let band: ClosedRange<Double>?
    let explanationKey: String?
    let date: String?
    let asOf: String?

    /// The date of the newest chart point when it is not today, otherwise nil
    /// (a current value needs no date).
    static func latestDayCaption(lastPoint: String?, today: String) -> String? {
        guard let lastPoint, !lastPoint.isEmpty, String(lastPoint.prefix(10)) != today else { return nil }
        return DisplayFormat.day(lastPoint, style: .short)
    }
}

extension TodayMonitorTile {
    /// Tile key -> destination. Unknown keys are not navigable.
    var destination: TodayMonitorDestination? {
        switch key {
        case "resting_hr": .metric("resting_heart_rate")
        case "hrv": .metric("heart_rate_variability")
        case "respiratory_rate": .metric("respiratory_rate")
        case "wrist_temp": .metric("wrist_temperature")
        case "spo2": .metric("blood_oxygen_saturation")
        case "sleep_duration": .sleep
        default: nil
        }
    }

    /// The usual range as a chart band. Wrist temperature is a deviation from
    /// the personal baseline on the tile but absolute degrees in the series,
    /// so no band is drawn there.
    var chartBand: ClosedRange<Double>? {
        guard key != "wrist_temp", let usualLow, let usualHigh,
              usualLow.isFinite, usualHigh.isFinite, usualLow <= usualHigh else { return nil }
        return usualLow...usualHigh
    }

    func chartContext(date: String?) -> MonitorChartContext {
        MonitorChartContext(key: key, label: label, valueText: displayValue, stateLabel: stateLabel, rangeText: rangeText,
                            band: chartBand, explanationKey: explanationKey, date: date, asOf: asOf)
    }
}

/// Header of the two-week view: the current value, its status, the usual
/// range and the "Why?" explanation.
struct MonitorChartHeader: View {
    let context: MonitorChartContext
    let latestDay: String?

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingXs) {
            DSAdaptiveRow(alignment: .firstTextBaseline) {
                Text(verbatim: context.valueText)
                    .font(.system(.title, design: .rounded).weight(.semibold))
                    .foregroundStyle(Color.dsHorizonText).monospacedDigit()
                    .accessibilityIdentifier("monitor-chart-value")
            } trailing: {
                if let key = context.explanationKey {
                    ExplanationWhyButton(key: key, date: context.date, subject: context.label)
                }
            }
            if let latestDay {
                Text("As of \(latestDay)")
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .accessibilityIdentifier("monitor-chart-as-of")
            }
            let detail = [context.stateLabel, context.rangeText].compactMap { $0 }.filter { !$0.isEmpty }
            if !detail.isEmpty {
                Text(verbatim: detail.joined(separator: " · "))
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing)
        .dsDetailCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("monitor-chart-header")
    }
}

/// `GET /api/monitor-series`: the monitor's own overnight or daily series for
/// one tile. Days without a value are absent. Decoding is lenient: a missing
/// `points` is empty, and a point without a usable date or value is skipped.
struct MonitorSeriesResponse: Decodable, Sendable, Equatable {
    struct Point: Decodable, Sendable, Equatable {
        let date: String
        let value: Double
    }

    let key: String?
    let from: String?
    let to: String?
    let points: [Point]

    private enum CodingKeys: String, CodingKey { case key, from, to, points }

    init(key: String? = nil, from: String? = nil, to: String? = nil, points: [Point]) {
        self.key = key; self.from = from; self.to = to; self.points = points
    }

    private struct LossyPoint: Decodable {
        let point: Point?
        init(from decoder: Decoder) throws {
            struct Raw: Decodable { let date: String?; let value: Double? }
            let raw = try? Raw(from: decoder)
            if let date = raw?.date, !date.isEmpty, let value = raw?.value, value.isFinite {
                point = Point(date: date, value: value)
            } else {
                point = nil
            }
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try? c.decode(String.self, forKey: .key)
        from = try? c.decode(String.self, forKey: .from)
        to = try? c.decode(String.self, forKey: .to)
        let raw = (try? c.decode([LossyPoint].self, forKey: .points)) ?? []
        points = raw.compactMap(\.point).sorted { $0.date < $1.date }
    }

    /// The same shape the metric chart already renders, so the chart code is
    /// shared. The summary is computed here because this endpoint sends none.
    func chartResponse(metric: String, window: MetricDateWindow) -> MetricDataResponse {
        let values = points.map(\.value)
        let summary = values.isEmpty ? nil : MetricDataSummary(
            last: values.last, avg: values.reduce(0, +) / Double(values.count),
            min: values.min(), max: values.max(), points: values.count, aggregation: "AVG")
        return MetricDataResponse(
            metric: metric, bucket: "day", agg: "AVG",
            points: points.map { DataPoint(date: $0.date, qty: $0.value, min: nil, max: nil) },
            bySource: nil, pointsBySource: nil, summary: summary,
            from: from ?? window.from, to: to ?? window.to)
    }
}

enum MonitorSeriesLoader {
    /// An older server has no such route: it answers 404/405 or a non-JSON page.
    static func isUnsupported(_ error: Error) -> Bool {
        switch error as? ServerError {
        case .http(let code, _): code == 404 || code == 405
        case .unexpectedContentType: true
        default: false
        }
    }

    /// The monitor's own series; the plain metric endpoint when the server
    /// does not have it yet.
    static func load(key: String, metric: String, window: MetricDateWindow,
                     series: (String, String, String) async throws -> MonitorSeriesResponse,
                     fallback: () async throws -> MetricDataResponse) async throws -> MetricDataResponse {
        do {
            return try await series(key, window.from, window.to).chartResponse(metric: metric, window: window)
        } catch {
            guard isUnsupported(error) else { throw error }
            return try await fallback()
        }
    }
}
