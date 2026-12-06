import SwiftUI
import Charts

/// Detail view for a Health overview section (recovery / sleep / activity /
/// cardio). Mirrors the web section page: summary → KPI details → curated
/// charts → "How it works" explainer cards. All content (including text and
/// chart picks) comes from `/api/section/{key}` so the server stays the
/// single source of truth for explanations.
struct SectionDetailView: View {
    let sectionKey: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var recoveryBriefing: BriefingResponse?
    private var appearance: DomainAppearance { DomainAppearance(key: sectionKey) }
    private var pageTitle: String {
        if let section { return section.title }
        switch sectionKey {
        case "sleep": return String(localized: "Sleep")
        case "activity": return String(localized: "Activity")
        case "cardio": return String(localized: "Cardio")
        default: return String(localized: "Recovery")
        }
    }
    @State private var todayInsights = TodayInsightsController()

    @State private var section: SectionResponse?
    @State private var pointsByChart: [SectionChart: [DataPoint]] = [:]
    @State private var readinessHistory: [ReadinessPoint] = []
    @State private var sleepNights: [SleepNight] = []
    @State private var days: Int = 30
    @State private var isLoading = false
    @State private var loadError: DashboardError?
    @State private var chartError: DashboardError?
    @State private var lastLoadedAt: Date?
    @State private var chartLoadGeneration = UUID()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: .dsSpacingLg) {
                if section == nil {
                    DomainPageHeader(title: pageTitle).domainHero(appearance)
                }
                if isLoading && section == nil {
                    ProgressView().accessibilityLabel("Loading").frame(maxWidth: .infinity, minHeight: 200)
                } else if let err = loadError, section == nil {
                    errorBlock(err)
                } else if let s = section {
                    if let loadError {
                        SyncRefreshBanner(message: loadError.message, detail: loadError.detail,
                                          lastLoadedAt: lastLoadedAt) { Task { await load() } }
                    }
                    sectionHero(s)
                    let details = sectionKey == "recovery" ? s.details : Array(s.details.dropFirst())
                    if !details.isEmpty { kpiBlock(Array(details.prefix(2))) }
                    if sectionKey == "recovery" {
                        DomainInsightSection(controller: todayInsights, slot: "recovery", appearance: appearance)
                    }
                    if !s.summary.isEmpty {
                        summaryBlock(s.summary)
                    }
                    if details.count > 2 { kpiBlock(Array(details.dropFirst(2))) }
                    if !s.charts.isEmpty { sectionRangePicker }
                    if let chartError, !isLoading {
                        DashboardErrorBlock(error: chartError, minHeight: 160) {
                            Task { await loadChartsForSelectedRange() }
                        }
                    } else {
                        ForEach(Array(s.charts.enumerated()), id: \.offset) { _, chart in
                            chartBlock(chart)
                        }
                    }
                }
                if let section, !section.explains.isEmpty { explainsBlock(section.explains) }
            }
            .foregroundStyle(Color.dsHorizonText)
            .padding(.dsSpacing)
            .padding(.bottom, .dsTabBarClearance)
        }
        .domainScrollViewport(appearance)
        .accessibilityIdentifier("section-scroll-\(sectionKey)")
        .background { DomainBackdrop(appearance: appearance) }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .refreshable {
            async let charts: Void = load()
            if sectionKey == "recovery" { await todayInsights.refresh() }
            await charts
        }
        .task { await load() }
        .modifier(RecoveryInsightLifecycle(controller: todayInsights, enabled: sectionKey == "recovery"))
    }

    // MARK: - Blocks

    private func sectionHero(_ section: SectionResponse) -> some View {
        VStack(spacing: .dsSpacingLg) {
            DomainPageHeader(title: pageTitle, date: recoveryBriefing?.date)
            if sectionKey == "recovery" {
                DomainGauge(value: recoveryBriefing?.recoveryPct.map { "\($0)%" } ?? "—", label: "Recovery", fraction: recoveryBriefing?.recoveryPct.map { Double($0) / 100 }, appearance: appearance)
                    .accessibilityIdentifier("domain-hero-recovery")
            } else if let first = section.details.first {
                DomainGauge(value: first.value, label: Text(verbatim: first.label), fraction: nil, appearance: appearance)
                    .accessibilityIdentifier("domain-hero-\(sectionKey)")
            }
        }
        .domainHero(appearance)
    }

    private var sectionRangePicker: some View {
        Picker("Chart range", selection: $days) {
            Text("7d").tag(7)
            Text("30d").tag(30)
            Text("90d").tag(90)
        }
        .pickerStyle(.segmented)
        .tint(appearance.accent)
        .onChange(of: days) { _, _ in
            Task { await loadChartsForSelectedRange() }
        }
    }

    private func summaryBlock(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            Text("Overview")
                .font(.dsCaption.weight(.semibold))
                .foregroundStyle(Color.dsHorizonTextSecondary)
            Text(text)
                .font(.dsBody)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing)
        .domainSurface(appearance)
    }

    private func kpiBlock(_ details: [SectionDetail]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), alignment: .top),
                                 count: dynamicTypeSize.isAccessibilitySize ? 1 : 2), spacing: .dsSpacingSm) {
            ForEach(details, id: \.self) { detail in
                DomainValueCard(title: Text(verbatim: detail.label), value: detail.value,
                                icon: detail.trend == "up" ? "arrow.up.right" : detail.trend == "down" ? "arrow.down.right" : appearance.icon,
                                appearance: appearance, note: detail.note)
            }
        }
    }

    @ViewBuilder
    private func chartBlock(_ c: SectionChart) -> some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            Text(c.label)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .foregroundStyle(Color.dsHorizonText)
                .accessibilityAddTraits(.isHeader)

            Group {
                if c.virtual == true {
                    readinessChartView(title: c.label, unit: c.unit, color: parseColor(c.color))
                } else if c.stacked == true {
                    sleepStagesChartView(title: c.label, unit: c.unit)
                } else if let metric = c.metric {
                    metricChartView(title: c.label, unit: c.unit, metric: metric, series: pointsByChart[c] ?? [], color: parseColor(c.color), isBar: c.type == "bar")
                }
            }
            .accessibilityIdentifier("section-chart-\(c.metric ?? (c.stacked == true ? "sleep-stages" : "readiness"))")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing)
        .domainSurface(appearance)
    }

    @ViewBuilder
    private func readinessChartView(title: String, unit: String?, color: Color) -> some View {
        let points = readinessHistory.compactMap { point -> (id: String, date: Date, score: Int)? in
            guard let date = Self.chartDate(point.date) else { return nil }
            return (point.id, date, point.score)
        }
        if points.isEmpty {
            chartPlaceholder
        } else {
            Chart(points, id: \.id) { p in
                LineMark(x: .value("Date", p.date),
                         y: .value("Score", p.score))
                    .foregroundStyle(color)
                    .interpolationMethod(.catmullRom)
                AreaMark(x: .value("Date", p.date),
                         y: .value("Score", p.score))
                    .foregroundStyle(color.opacity(0.10))
                    .interpolationMethod(.catmullRom)
            }
            .chartYScale(domain: 0...100)
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, 50, 100]) { _ in
                    AxisGridLine().foregroundStyle(Color.dsHorizonBorder)
                    AxisValueLabel().foregroundStyle(Color.dsHorizonTextSecondary)
                }
            }
            .chartXAxis { dashboardDateAxis(ticks: xTicks(points.map(\.date)), style: xStyle) }
            .dashboardYAxisUnit(unit)
            .dynamicTypeSize(...DashboardChartAxis.labelSizeLimit)
            .frame(height: 160)
            .dashboardChartAccessibility(DashboardChartAccessibility(
                title: title, unit: unit,
                series: [.init(name: String(localized: "Score"), points: points.map { ($0.date, Double($0.score)) })]
            ))
        }
    }

    @ViewBuilder
    private func sleepStagesChartView(title: String, unit: String?) -> some View {
        let points = stagePoints
        if points.isEmpty {
            chartPlaceholder
        } else {
            Chart(points) { p in
                BarMark(x: .value("Date", p.date, unit: .day, calendar: MetricDateWindow.calendar),
                        y: .value("Hours", p.hours), width: .ratio(0.8))
                    .foregroundStyle(by: .value("Stage", p.stage))
            }
            .chartForegroundStyleScale([
                "Deep":   Color.dsSleep,
                "Core":   Color.dsSleepStageCore,
                "REM":    Color.dsCardio,
                "Asleep": Color.dsSleepUnspecified,
                "Awake":  Color.dsSleepStageAwake,
            ])
            .chartLegend(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine().foregroundStyle(Color.dsHorizonBorder)
                    AxisValueLabel().foregroundStyle(Color.dsHorizonTextSecondary)
                }
            }
            .chartXAxis { dashboardDateAxis(ticks: xTicks(points.map(\.date), centered: true), style: xStyle) }
            .dashboardYAxisUnit(stageUnit(unit))
            .dynamicTypeSize(...DashboardChartAxis.labelSizeLimit)
            .frame(height: 180)
            .dashboardChartAccessibility(DashboardChartAccessibility(
                title: title, unit: stageUnit(unit),
                series: SleepStageName.series(points.map { ($0.date, $0.stage, $0.hours) }),
                isContinuous: false,
                latestDescription: latestNightDescription(points)
            ))
            SleepStageLegend(hasUnspecified: points.contains { $0.stage == "Asleep" && $0.hours > 0 })
        }
    }

    @ViewBuilder
    private func metricChartView(title: String, unit: String?, metric: String, series: [DataPoint], color: Color, isBar: Bool) -> some View {
        let points = series.compactMap { point -> (id: String, date: Date, qty: Double)? in
            guard let date = Self.chartDate(point.date) else { return nil }
            return (point.date, date, point.qty)
        }
        if points.isEmpty {
            chartPlaceholder
        } else {
            Chart(points, id: \.id) { p in
                if isBar {
                    BarMark(x: .value("Date", p.date, unit: .day, calendar: MetricDateWindow.calendar),
                            y: .value("Value", p.qty), width: .ratio(0.8))
                        .foregroundStyle(color)
                } else {
                    LineMark(x: .value("Date", p.date),
                             y: .value("Value", p.qty))
                        .foregroundStyle(color)
                        .interpolationMethod(.catmullRom)
                    AreaMark(x: .value("Date", p.date),
                             y: .value("Value", p.qty))
                        .foregroundStyle(color.opacity(0.10))
                        .interpolationMethod(.catmullRom)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine().foregroundStyle(Color.dsHorizonBorder)
                    AxisValueLabel().foregroundStyle(Color.dsHorizonTextSecondary)
                }
            }
            .chartXAxis { dashboardDateAxis(ticks: xTicks(points.map(\.date), centered: isBar), style: xStyle) }
            .chartPlotStyle { plot in plot.clipped() }
            .dsChartYScale(domain: DashboardChartScale.domain(
                for: metric,
                values: points.map(\.qty),
                isBar: isBar
            ))
            .dashboardYAxisUnit(unit)
            .dynamicTypeSize(...DashboardChartAxis.labelSizeLimit)
            .frame(height: 160)
            .dashboardChartAccessibility(DashboardChartAccessibility(
                title: title, unit: unit,
                series: [.init(name: title, points: points.map { ($0.date, $0.qty) })],
                isContinuous: !isBar
            ))
        }
    }

    /// The server's unit for the stage chart, or the localized "Hours".
    private func stageUnit(_ unit: String?) -> String {
        guard let unit, !unit.trimmingCharacters(in: .whitespaces).isEmpty else { return String(localized: "Hours") }
        return unit
    }

    private func xTicks(_ dates: [Date], centered: Bool = false) -> [Date] {
        DashboardChartAxis.ticks(dates, accessibilitySize: dynamicTypeSize.isAccessibilitySize, centered: centered)
    }

    private var xStyle: DisplayFormat.DayStyle {
        dynamicTypeSize.isAccessibilitySize ? .numeric : .short
    }

    /// "Deep 1h 20m, Core 3h 5m, …" for the newest plotted night.
    private func latestNightDescription(_ points: [SleepStageChartPoint]) -> String? {
        guard let last = points.map(\.date).max() else { return nil }
        return points.filter { $0.date == last }
            .map { "\(SleepStageName.localized($0.stage)) \(SleepPresentation.hours($0.hours))" }
            .joined(separator: ", ")
    }

    private var chartPlaceholder: some View {
        Group {
            if isLoading {
                ProgressView().accessibilityLabel("Loading")
            } else {
                Text("No data in this range.")
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 100)
    }

    private var stagePoints: [SleepStageChartPoint] {
        var out: [SleepStageChartPoint] = []
        for n in sleepNights {
            guard let date = Self.chartDate(n.date) else { continue }
            // Same stack as SleepView, including the coarse "Asleep" band
            // (Codex review on PR #11); stages the server omits are skipped.
            for segment in n.stageSegments {
                out.append(SleepStageChartPoint(id: "\(n.date)-\(segment.stage)", date: date, stage: segment.stage, hours: segment.hours))
            }
        }
        return out
    }

    // "How it works" — server-curated educational text. Real value of this view.
    private func explainsBlock(_ explains: [SectionExplain]) -> some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            Text("How it works").font(.dsBody.weight(.semibold)).foregroundStyle(Color.dsHorizonText)
            VStack(spacing: .dsSpacingSm) {
                ForEach(explains, id: \.self) { e in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(e.title)
                            .font(.system(.title3, design: .rounded).weight(.semibold))
                            .foregroundStyle(Color.dsHorizonText)
                        Text(e.body)
                            .font(.dsBodySm)
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.dsSpacing)
                    .domainSurface(appearance)
                }
            }
        }
    }

    private func errorBlock(_ err: DashboardError) -> some View {
        DashboardErrorBlock(error: err) { Task { await load() } }
    }

    // MARK: - Load

    private func load() async {
        let requestGeneration = UUID()
        chartLoadGeneration = requestGeneration
        isLoading = true
        // Only the newest generation owns the spinner, including on early return.
        defer { if requestGeneration == chartLoadGeneration { isLoading = false } }
        loadError = nil
        chartError = nil
        async let overview: Void = loadRecoveryOverview(generation: requestGeneration)
        do {
            let s = try await ServerClient.shared.section(sectionKey)
            guard !Task.isCancelled, requestGeneration == chartLoadGeneration else { return }
            self.section = s
            lastLoadedAt = Date()
            await loadCharts(for: s, days: days, generation: requestGeneration)
        } catch {
            // Cancelled loads are ignored; the spinner is reset below.
            if requestGeneration == chartLoadGeneration, !Task.isCancelled,
               let mapped = DashboardError.make(error) {
                loadError = mapped
            }
        }
        await overview
    }

    private func loadRecoveryOverview(generation: UUID) async {
        guard sectionKey == "recovery" else { return }
        let value = try? await ServerClient.shared.healthBriefing()
        guard !Task.isCancelled, generation == chartLoadGeneration else { return }
        recoveryBriefing = value
    }

    private func loadChartsForSelectedRange() async {
        guard let section else { return }
        let requestGeneration = UUID()
        chartLoadGeneration = requestGeneration
        isLoading = true
        defer { if requestGeneration == chartLoadGeneration { isLoading = false } }
        chartError = nil
        pointsByChart = [:]
        sleepNights = []
        readinessHistory = []
        await loadCharts(for: section, days: days, generation: requestGeneration)
    }

    /// Sum type for the chart-data fetcher results. Sendable so it travels
    /// cleanly through TaskGroup under Swift 6 strict concurrency.
    private enum ChartChunk: Sendable {
        case readiness([ReadinessPoint])
        case sleepStages([SleepNight])
        case metric(SectionChart, [DataPoint])
        /// A failed request; nil error means it was cancelled and is ignored.
        case failed(DashboardError?)
    }

    private struct SleepStageChartPoint: Identifiable {
        let id: String
        let date: Date
        let stage: String
        let hours: Double
    }

    /// A slower chart must not delay its siblings or overwrite a newer period.
    private func loadCharts(for s: SectionResponse, days: Int, generation: UUID) async {
        let cal = Calendar(identifier: .gregorian)
        let now = Date.now
        let to = isoDate(now)
        let from = isoDate(cal.date(byAdding: .day, value: -(days - 1), to: now) ?? now)

        await withTaskGroup(of: ChartChunk?.self) { group in
            for chart in s.charts {
                if chart.virtual == true {
                    group.addTask {
                        do { return .readiness(try await ServerClient.shared.readinessHistory(days: days)) }
                        catch { return .failed(DashboardError.make(error)) }
                    }
                } else if chart.stacked == true {
                    group.addTask {
                        do { return .sleepStages(try await ServerClient.shared.sleepNights(from: from, to: to)) }
                        catch { return .failed(DashboardError.make(error)) }
                    }
                } else if let metric = chart.metric {
                    group.addTask {
                        do {
                            let resp = try await ServerClient.shared.metricData(
                                name: metric, from: from, to: to, bucket: "day", aggregation: chart.agg
                            )
                            return .metric(chart, resp.points ?? [])
                        } catch {
                            return .failed(DashboardError.make(error))
                        }
                    }
                } else {
                    group.addTask { nil }
                }
            }
            for await chunk in group {
                guard !Task.isCancelled, generation == chartLoadGeneration else {
                    group.cancelAll()
                    return
                }
                switch chunk {
                case .readiness(let pts):           readinessHistory = pts
                case .sleepStages(let nights):      sleepNights = nights
                case .metric(let chart, let pts):   pointsByChart[chart] = pts
                case .failed(let error):            if let error { chartError = error }
                case .none:                         break
                }
            }
        }
    }



    // MARK: - Helpers

    /// Section APIs return day buckets as ISO date strings. Feeding those
    /// strings directly to Charts makes X categorical and produces one
    /// overlapping label per sample. Date values preserve the real time axis.
    private static func chartDate(_ raw: String) -> Date? {
        try? Date(raw, strategy: .iso8601.year().month().day())
    }

    private func trendColor(_ trend: String?) -> Color {
        switch trend {
        case "up", "positive": return .dsGood
        case "down", "negative": return .dsDanger
        case "stable": return .dsHorizonTextSecondary
        default: return .dsHorizonTextSecondary
        }
    }

    /// Parse "#rrggbb" hex from server. Falls back to the domain accent.
    private func parseColor(_ hex: String?) -> Color {
        guard let hex, hex.hasPrefix("#"), hex.count == 7 else { return appearance.accent }
        let scanner = Scanner(string: String(hex.dropFirst()))
        var rgb: UInt64 = 0
        guard scanner.scanHexInt64(&rgb) else { return appearance.accent }
        return Color(
            .sRGB,
            red:   Double((rgb >> 16) & 0xff) / 255,
            green: Double((rgb >> 8)  & 0xff) / 255,
            blue:  Double(rgb         & 0xff) / 255,
            opacity: 1
        )
    }

    private func isoDate(_ date: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

private struct RecoveryInsightLifecycle: ViewModifier {
    let controller: TodayInsightsController
    let enabled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.insightLifecycle(controller) } else { content }
    }
}
