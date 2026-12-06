import SwiftUI
import Charts

struct MetricDetailView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let metric: String
    let displayName: String?
    let unit: String
    let unitStatus: String?
    let variantLabel: String?

    init(metric: String, displayName: String?, unit: String = "", unitStatus: String? = nil, variantLabel: String? = nil) {
        self.metric = metric
        self.displayName = displayName
        self.unit = unit
        self.unitStatus = unitStatus
        self.variantLabel = variantLabel
    }

    @State private var controller = MetricDetailController()
    @State private var historicalRange: MetricDateWindow?
    @State private var days: Int = 30
    private var points: [DataPoint] { controller.points }
    private var isLoading: Bool { controller.isLoading }
    private var loadError: DashboardError? { controller.loadError }
    private var selectedWindow: MetricDateWindow {
        MetricDateWindow.ending(at: historicalRange?.to ?? MetricDateWindow.iso(Date(), timeZone: .current),
                                days: days, minimum: historicalRange?.from)!
    }

    private var isSum: Bool { controller.aggregation?.uppercased() == "SUM" }

    var body: some View {
        let window = selectedWindow
        ScrollView {
            VStack(spacing: .dsSpacingLg) {
                rangePicker
                if let variantLabel, !variantLabel.isEmpty {
                    Text(verbatim: variantLabel)
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("metric-detail-variant")
                }
                if let notice = unitMetadata.notice {
                    Text(verbatim: notice)
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("metric-unit-notice")
                }
                if historicalRange != nil {
                    Button("Current period") { self.historicalRange = nil }
                        .buttonStyle(DSSecondaryButtonStyle())
                        .accessibilityIdentifier("metric-current-period")
                }
                if let loadError, !points.isEmpty {
                    VStack(alignment: .leading, spacing: .dsSpacingSm) {
                        Text("Couldn’t update this period. The chart still shows the previous dates.")
                        Text(verbatim: loadError.message)
                        if let detail = loadError.detail { Text(verbatim: detail) }
                        Button("Retry") { Task { await load() } }
                    }
                    .font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                    .accessibilityIdentifier("metric-refresh-error")
                }
                if isLoading && points.isEmpty {
                    ProgressView().accessibilityLabel("Loading").frame(maxWidth: .infinity, minHeight: 220)
                } else if let err = loadError, points.isEmpty {
                    DashboardErrorBlock(error: err, minHeight: 200) { Task { await load() } }
                } else if points.isEmpty {
                    VStack(spacing: .dsSpacingSm) {
                        emptyState(historicalRange == nil ? "No data in this range." : "No records are available for these dates.", isError: false)
                        if let window = controller.displayedWindow {
                            Text(window.caption).font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                        }
                        if historicalRange == nil, let range = controller.availableRange {
                            Text("Available records: \(range.caption)")
                                .font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                            Button("Show latest records") { historicalRange = range }
                                .buttonStyle(DSSecondaryButtonStyle())
                                .accessibilityIdentifier("metric-latest-records")
                        }
                    }
                } else {
                    chartCard
                    statsCard
                }
            }
            .padding(.dsSpacing)
            .padding(.bottom, .dsTabBarClearance)
        }
        .scrollEdgeEffectStyle(.hard, for: .top)
        .background(Color.dsHorizonBackground)
        .navigationTitle(Text(verbatim: displayName ?? metric))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("metric-detail-\(metric)")
        .refreshable { await load() }
        .task(id: "\(metric)|\(window.from)|\(window.to)|\(historicalRange != nil)") {
            await controller.load(metric: metric, window: window)
        }
    }

    // MARK: - Range picker

    private var rangePicker: some View {
        Picker("Chart range", selection: $days) {
            Text("7d").tag(7)
            Text("30d").tag(30)
            Text("90d").tag(90)
        }
        .pickerStyle(.segmented)
    }

    // MARK: - Chart

    private var chartCard: some View {
        let chartPoints = points.compactMap { point -> (id: String, date: Date, qty: Double)? in
            guard let date = chartDate(point.date) else { return nil }
            return (point.date, date, point.qty)
        }
        return VStack(alignment: .leading, spacing: .dsSpacingSm) {
            DSAdaptiveRow(alignment: .firstTextBaseline) {
                Text("Daily values")
                    .font(.dsBody.weight(.semibold))
                    .foregroundStyle(Color.dsHorizonText)
                    .accessibilityAddTraits(.isHeader)
            } trailing: {
                if !displayUnit.isEmpty {
                    Text(displayUnit)
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .accessibilityIdentifier("metric-chart-unit")
                }
            }
            Text(selectedRangeCaption)
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .accessibilityIdentifier("metric-chart-dates")

            Chart(chartPoints, id: \.id) { p in
            if isSum {
                BarMark(
                    x: .value("Date", p.date, unit: .day, calendar: MetricDateWindow.calendar),
                    y: .value("Value", p.qty),
                    width: .ratio(0.8)
                )
                .foregroundStyle(Color.dsAccent)
            } else {
                LineMark(
                    x: .value("Date", p.date),
                    y: .value("Value", p.qty)
                )
                .foregroundStyle(Color.dsAccent)
                .interpolationMethod(.catmullRom)
                AreaMark(
                    x: .value("Date", p.date),
                    y: .value("Value", p.qty)
                )
                .foregroundStyle(Color.dsAccent.opacity(0.10))
                .interpolationMethod(.catmullRom)
            }
            }
            .chartXAxis {
                dashboardDateAxis(
                    ticks: DashboardChartAxis.ticks(chartPoints.map(\.date),
                                                    accessibilitySize: dynamicTypeSize.isAccessibilitySize,
                                                    centered: isSum)
                )
            }
            .chartPlotStyle { plot in plot.clipped() }
            .dsChartYScale(domain: DashboardChartScale.domain(
            for: metric,
            values: chartPoints.map(\.qty),
            isBar: isSum
            ))
            .dynamicTypeSize(...DashboardChartAxis.labelSizeLimit)
            .frame(height: 220)
            .dashboardChartAccessibility(DashboardChartAccessibility(
                title: displayName ?? metric, unit: displayUnit,
                series: [.init(name: displayName ?? metric, points: chartPoints.map { ($0.date, $0.qty) })],
                isContinuous: !isSum
            ))
            .accessibilityIdentifier("metric-detail-chart")
        }
        .padding(.dsSpacing)
        .dsDetailCard()
    }

    // MARK: - Stats card

    private var statsCard: some View {
        let stats = MetricStatsPresentation(summary: controller.summary, unit: displayUnit)
        return VStack(alignment: .leading, spacing: 0) {
            if let notice = unitMetadata.notice {
                Text(verbatim: notice)
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.dsSpacing)
            }
            statsRow(label: "Latest",  value: stats.last)
            Divider().padding(.leading, .dsSpacing)
            statsRow(label: "Average", value: stats.avg)
            Divider().padding(.leading, .dsSpacing)
            statsRow(label: "Min",     value: stats.min)
            Divider().padding(.leading, .dsSpacing)
            statsRow(label: "Max",     value: stats.max)
            if let range = controller.availableRange {
                Divider().padding(.leading, .dsSpacing)
                statsRow(label: "Recorded since", value: DisplayFormat.day(range.from))
            }
        }
        .dsDetailCard()
    }

    private func statsRow(label: LocalizedStringKey, value: String) -> some View {
        DSAdaptiveRow {
            Text(label)
                .font(.dsBody)
                .foregroundStyle(Color.dsHorizonText)
        } trailing: {
            Text(value)
                .font(.dsMono)
                .foregroundStyle(Color.dsHorizonTextSecondary)
        }
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, 12)
    }

    // MARK: - Empty / error

    private func emptyState(_ message: LocalizedStringKey, isError: Bool) -> some View {
        VStack(spacing: .dsSpacingSm) {
            Image(systemName: isError ? "exclamationmark.triangle" : "chart.xyaxis.line")
                .font(.system(size: 40))
                .accessibilityHidden(true)
                .foregroundStyle(isError ? Color.dsDanger : Color.dsHorizonTextSecondary)
            Text(message)
                .font(.dsBodySm)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .multilineTextAlignment(.center)
            if isError {
                Button("Retry") { Task { await load() } }
                    .buttonStyle(DSSecondaryButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, minHeight: 200)
    }

    // MARK: - Load

    private func load() async {
        let window = selectedWindow
        await controller.load(metric: metric, window: window)
    }

    private var unitMetadata: MetricUnitMetadata {
        MetricUnitMetadata(metric: metric, units: unit, status: unitStatus)
    }

    private var displayUnit: String {
        unitMetadata.displayUnit ?? ""
    }

    private var selectedRangeCaption: String {
        controller.displayedWindow?.caption ?? ""
    }

    private func chartDate(_ raw: String) -> Date? {
        MetricDateWindow.date(raw)
    }

    /// Take the first 10 chars (`YYYY-MM-DD`) of a server timestamp.
    private func shortDate(_ s: String) -> String {
        guard s.count >= 10 else { return s }
        return String(s.prefix(10))
    }
}
