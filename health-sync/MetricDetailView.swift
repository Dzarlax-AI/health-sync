import SwiftUI
import Charts

struct MetricDetailView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let metric: String
    let displayName: String?
    let unit: String
    let unitStatus: String?
    let variantLabel: String?
    /// Axis bounds from `/api/metrics`, used until the data response brings its own.
    let catalogAxis: DashboardChartScale.AxisHint?
    /// Set when opened from a Today monitor tile: a fixed two-week window,
    /// the personal usual range as a band, the current value and its explanation.
    let monitor: MonitorChartContext?
    private let historicalDetail: Bool

    init(metric: String, displayName: String?, unit: String = "", unitStatus: String? = nil, variantLabel: String? = nil,
         catalogAxis: DashboardChartScale.AxisHint? = nil, monitor: MonitorChartContext? = nil,
         initialHistory: MetricDateWindow? = nil) {
        self.historicalDetail = initialHistory != nil
        _historicalRange = State(initialValue: initialHistory)
        self.monitor = monitor
        if let monitor {
            // The tile's own series; the metric endpoint on a server without it.
            _controller = State(initialValue: MetricDetailController(data: { metric, window, days in
                try await MonitorSeriesLoader.load(
                    key: monitor.key, metric: metric, window: window,
                    series: { try await ServerClient.shared.monitorSeries(key: $0, from: $1, to: $2) },
                    fallback: {
                        if let days { return try await ServerClient.shared.metricData(name: metric, days: days, bucket: "day") }
                        return try await ServerClient.shared.metricData(name: metric, from: window.from, to: window.to, bucket: "day")
                    })
            }))
        }
        _days = State(initialValue: monitor == nil ? (initialHistory?.dayCount ?? 30) : MonitorChartContext.days)
        self.metric = metric
        self.displayName = displayName
        self.unit = unit
        self.unitStatus = unitStatus
        self.variantLabel = variantLabel
        self.catalogAxis = catalogAxis
    }

    @State private var controller: MetricDetailController = MetricDetailController()
    @State private var historicalRange: MetricDateWindow?
    @State private var days: Int = 30
    /// Catalog name first (passed in, or looked up by id), the machine id last.
    private var resolvedName: String {
        displayName.flatMap { $0.isEmpty ? nil : $0 } ?? MetricNameStore.shared.name(for: metric) ?? metric
    }
    private var points: [DataPoint] { controller.points }
    private var isLoading: Bool { controller.isLoading }
    private var loadError: DashboardError? { controller.loadError }
    private var selectedWindow: MetricDateWindow {
        MetricDateWindow.ending(at: historicalRange?.to ?? MetricDateWindow.iso(Date(), timeZone: .current),
                                days: days, minimum: historicalDetail ? nil : historicalRange?.from)!
    }

    private var isSum: Bool { controller.aggregation?.uppercased() == "SUM" }

    @ViewBuilder var body: some View {
        if monitor == nil, !historicalDetail {
            MetricScreenView(metric: metric, title: resolvedName, variant: variantLabel, days: $days) { last in
                if let last, let history = MetricDateWindow.ending(at: last, days: days) {
                    MetricDetailView(metric: metric, displayName: resolvedName, unit: unit, unitStatus: unitStatus,
                                     variantLabel: variantLabel, catalogAxis: catalogAxis, initialHistory: history)
                } else {
                    nativeDetail
                }
            }
            .id(metric)
        } else {
            nativeDetail
        }
    }

    @ViewBuilder private var nativeDetail: some View {
        let window = selectedWindow
        ScrollView {
            VStack(spacing: .dsSpacingLg) {
                if let monitor {
                    MonitorChartHeader(context: monitor, latestDay: monitorLatestDay)
                } else {
                    rangePicker
                }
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
                    DashboardLoadingBlock(minHeight: 220)
                } else if let err = loadError, points.isEmpty {
                    DashboardErrorBlock(error: err, minHeight: 200) { Task { await load() } }
                } else if points.isEmpty {
                    VStack(spacing: .dsSpacingSm) {
                        if let latest = controller.latest {
                            // Never an empty block while an older value exists.
                            latestValueCard(latest)
                        } else {
                            DashboardEmptyBlock(message: historicalRange == nil ? "No data in this range." : "No records are available for these dates.",
                                                symbol: "chart.xyaxis.line", minHeight: 200)
                        }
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
                if monitor == nil, let plain = MetricNameStore.shared.entries[metric]?.plain {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(Color.dsHorizonAccent)
                            .accessibilityHidden(true)
                        Text(verbatim: plain)
                            .font(.subheadline).lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("metric-about")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.dsSpacing)
                    .horizonSurface()
                }
            }
            .padding(.dsSpacing)
            .dsTabBarPadding()
            .readableDashboard()
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(Color.dsHorizonBackground)
        .navigationTitle(Text(verbatim: resolvedName))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("metric-detail-\(metric)")
        .refreshAfterSync(manual: {
            if monitor != nil { await MetricNameStore.shared.ensureLoaded() }
            await load()
        }) { await load(quiet: true) }
        .task(id: monitor == nil ? "" : metric) {
            if monitor != nil { await MetricNameStore.shared.ensureLoaded() }
        }
        .task(id: "\(metric)|\(window.from)|\(window.to)|\(historicalRange != nil)") {
            await load()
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

            Chart {
            if let band = monitor?.band, !isSum, let first = chartPoints.first?.date, let last = chartPoints.last?.date {
                // One point has no span of its own: give the band half a day each side.
                let single = last <= first
                RectangleMark(
                    xStart: .value("Start", single ? first.addingTimeInterval(-43_200) : first),
                    xEnd: .value("End", single ? last.addingTimeInterval(43_200) : last),
                    yStart: .value("Usual low", band.lowerBound),
                    yEnd: .value("Usual high", band.upperBound)
                )
                .foregroundStyle(Color.dsAccent.opacity(0.14))
                .accessibilityHidden(true)
            }
            ForEach(chartPoints, id: \.id) { p in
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
            values: chartPoints.map(\.qty) + (monitor?.band.map { [$0.lowerBound, $0.upperBound] } ?? []),
            isBar: isSum,
            axis: controller.axis ?? catalogAxis
            ))
            .dynamicTypeSize(...DashboardChartAxis.labelSizeLimit)
            .frame(height: 220)
            .dashboardChartAccessibility(DashboardChartAccessibility(
                title: resolvedName, unit: displayUnit,
                series: [.init(name: resolvedName, points: chartPoints.map { ($0.date, $0.qty) })],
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
            statsRow(label: "Latest", value: latestText(stats.last))
            // The daily-quantity response carries no summary yet: a row
            // without a server value is left out rather than shown as "—".
            optionalStatsRow("Average", stats.avg)
            optionalStatsRow("Min", stats.min)
            optionalStatsRow("Max", stats.max)
            if let range = controller.availableRange {
                Divider().padding(.leading, .dsSpacing)
                statsRow(label: "Recorded since", value: DisplayFormat.day(range.from))
            }
        }
        .dsDetailCard()
    }

    /// The summary's last value, else the newest point exactly as served.
    private func latestText(_ last: String) -> String {
        guard let point = points.last else { return last }
        let value = last == MetricStatsPresentation.placeholder
            ? MetricStatsPresentation(summary: MetricDataSummary(last: point.qty), unit: displayUnit).last : last
        guard value != MetricStatsPresentation.placeholder else { return value }
        if historicalRange != nil, let date = LatestDating.day(point.date) {
            return value + " · " + DisplayFormat.day(date)
        }
        return LatestDating.labeled(value, date: point.date, today: serverToday)
    }

    @ViewBuilder
    private func optionalStatsRow(_ label: LocalizedStringKey, _ value: String) -> some View {
        if value != MetricStatsPresentation.placeholder {
            Divider().padding(.leading, .dsSpacing)
            statsRow(label: label, value: value)
        }
    }

    /// The server's own "today" when it resolved the current period; nil for a
    /// historical page, where every date is worth showing.
    private var serverToday: String? {
        historicalRange == nil ? controller.displayedWindow?.to : nil
    }

    /// The window has no points: show the newest known value with its day.
    private func latestValueCard(_ latest: LatestValue) -> some View {
        let unitText = displayUnit.isEmpty ? latest.unit : displayUnit
        let number = DisplayFormat.number(latest.value)
        let text = unitText.isEmpty ? number : "\(number) \(unitText)"
        return VStack(alignment: .leading, spacing: 0) {
            Text(historicalRange == nil ? "No data in this range." : "No records are available for these dates.")
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.dsSpacing)
            Divider().padding(.leading, .dsSpacing)
            statsRow(label: "Latest", value: text + (LatestDating.day(latest.date).map { " · " + DisplayFormat.day($0) } ?? ""))
                .accessibilityIdentifier("metric-latest-value")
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

    // MARK: - Load

    private func load(quiet: Bool = false) async {
        let window = selectedWindow
        // The current period is "the last N days" as the server sees them;
        // a historical page keeps its explicit dates.
        await controller.load(metric: metric, window: window,
                              currentDays: historicalRange == nil ? days : nil, quiet: quiet)
    }

    private var unitMetadata: MetricUnitMetadata {
        // A monitor tile opens this screen without a catalog row, so its unit
        // comes from the metric catalog (loaded below) rather than the caller.
        if monitor != nil, unit.isEmpty, unitStatus == nil,
           let catalog = MetricNameStore.shared.unitMetadata(for: metric) {
            return catalog
        }
        return MetricUnitMetadata(metric: metric, units: unit, status: unitStatus)
    }

    private var displayUnit: String {
        unitMetadata.displayUnit ?? ""
    }

    private var selectedRangeCaption: String {
        controller.displayedWindow?.caption ?? ""
    }

    /// The header shows the tile's snapshot, so its date is the tile's own
    /// as_of, never the date of independently loaded chart points.
    private var monitorLatestDay: String? {
        MonitorChartContext.latestDayCaption(lastPoint: monitor?.asOf,
                                             today: MetricDateWindow.iso(Date(), timeZone: .current))
    }

    private func chartDate(_ raw: String) -> Date? {
        MetricDateWindow.date(raw)
    }
}
