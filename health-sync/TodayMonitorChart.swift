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
        MonitorChartContext(label: label, valueText: displayValue, stateLabel: stateLabel, rangeText: rangeText,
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
