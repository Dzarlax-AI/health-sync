import SwiftUI
import Charts

/// Detail view for a Health overview section (recovery / sleep / activity /
/// cardio). Mirrors the web section page: summary → KPI details → curated
/// charts → "How it works" explainer cards. All content (including text and
/// chart picks) comes from `/api/section/{key}` so the server stays the
/// single source of truth for explanations.
struct SectionDetailView: View {
    let sectionKey: String
    let workoutID: String?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The briefing: the recovery hero's score, and "today" for every dated value.
    @State private var recoveryBriefing: BriefingResponse?
    private var today: String? { recoveryBriefing?.effectiveToday }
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
    /// Server display bounds per chart (`axis_min`/`axis_max`, #350).
    @State private var axisByChart: [SectionChart: DashboardChartScale.AxisHint] = [:]
    @State private var readinessHistory: [ReadinessPoint] = []
    @State private var sleepNights: [SleepNight] = []
    @State private var days = DashboardScreenRequest.sectionDays
    @State private var isLoading = false
    @State private var loadError: DashboardError?
    @State private var chartError: DashboardError?
    /// Charts a quiet refresh left with nothing to show; the others stay.
    @State private var failedCharts: [SectionChart: DashboardError] = [:]
    @State private var lastLoadedAt: Date?
    @State private var chartLoadGeneration = UUID()

    @State private var showsServerScreen = false
    @State private var screen: ServerScreenContainerModel

    init(sectionKey: String, workoutID: String? = nil) {
        self.workoutID = workoutID
        self.sectionKey = sectionKey
        _screen = State(initialValue: DashboardScreenRequest.section(sectionKey).model(days: DashboardScreenRequest.sectionDays))
    }

    var body: some View {
        DashboardViewport { width in
            ScrollView {
                page
                    .frame(width: width, alignment: .leading)
                    .padding(.vertical, .dsSpacing)
                    .dsTabBarPadding()
                    .frame(maxWidth: .infinity)
            }
        }
        .domainScrollViewport(appearance)
        .accessibilityIdentifier("section-scroll-\(sectionKey)")
        .background { DomainBackdrop(appearance: appearance) }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .modifier(NativeScreenLifecycle(model: screen, showsServerScreen: showsServerScreen,
                                        insights: sectionKey == "recovery" ? todayInsights : nil,
                                        hasData: section != nil) { loadImmediately in
            guard loadImmediately else { return }
            async let names: Void = MetricNameStore.shared.ensureLoaded()
            await load()
            await names
        } refresh: { quiet in
            async let charts: Void = load(quiet: quiet)
            if sectionKey == "recovery" { await todayInsights.refresh() }
            await charts
        })
    }

    // MARK: - Blocks

    private var page: some View {
        ServerScreenContainer(key: screen.key, params: screen.host.params, model: screen,
                              appearance: appearance, fallbackTitle: pageTitle,
                              showsServerScreen: $showsServerScreen, insight: { slot in
            guard sectionKey == "recovery", slot == "recovery" else { return nil }
            return AnyView(DomainInsightSection(controller: todayInsights, slot: slot, appearance: appearance)
                .insightLifecycle(todayInsights))
        }) {
            legacyContent
        } empty: {
            emptyRange
        }
        .environment(\.focusedWorkoutID, workoutID)
        .environment(\.domainTitleInBar, true)
        .foregroundStyle(Color.dsHorizonText)
    }

    private var legacyContent: some View {
        DashboardStack(spacing: .dsSpacingLg) {
            if isLoading && section == nil {
                DashboardLoadingBlock(minHeight: 200)
            } else if let err = loadError, section == nil {
                errorBlock(err)
            } else if let s = section {
                if let loadError {
                    SyncRefreshBanner(message: loadError.message, detail: loadError.detail,
                                      lastLoadedAt: lastLoadedAt) { Task { await load() } }
                }
                if sectionKey == "activity", let feed = s.workouts {
                    WorkoutHistoryView(feed: feed, target: workoutID)
                }
                sectionHero(s)
                let details = sectionKey == "recovery" ? s.details : Array(s.details.dropFirst())
                if !details.isEmpty { kpiBlock(Array(details.prefix(2))) }
                if sectionKey == "recovery" {
                    DomainInsightSection(controller: todayInsights, slot: "recovery", appearance: appearance).dashboardCard()
                }
                if !s.summary.isEmpty {
                    summaryBlock(s.summary).dashboardCard()
                }
                if details.count > 2 { kpiBlock(Array(details.dropFirst(2))) }
                if !s.charts.isEmpty { sectionRangePicker }
                if let chartError, !isLoading {
                    DashboardErrorBlock(error: chartError, minHeight: 160) {
                        Task { await loadChartsForSelectedRange() }
                    }
                } else {
                    ForEach(Array(s.charts.enumerated()), id: \.offset) { _, chart in
                        if let error = failedCharts[chart] {
                            DashboardErrorBlock(error: error, minHeight: 160) {
                                Task { await loadChartsForSelectedRange() }
                            }
                        } else {
                            chartBlock(chart)
                        }
                    }
                }
            }
            if let section, !section.explains.isEmpty { explainsBlock(section.explains) }
        }
    }

    private func sectionHero(_ section: SectionResponse) -> some View {
        VStack(spacing: .dsSpacingLg) {
            // Until today's score arrives the hero shows the latest one and
            // the header names its day.
            let latest = recoveryBriefing?.displayedRecovery
            let firstDate = sectionKey == "recovery" ? nil
                : section.details.first.flatMap { LatestDating.shortDate($0.asOf, today: today) == nil ? nil : $0.asOf }
            DomainPageHeader(date: latest?.date ?? firstDate ?? (sectionKey == "recovery" ? recoveryBriefing?.date : nil))
            if sectionKey == "recovery" {
                let value = latest?.wholeNumber
                DomainGauge(value: value.map { "\($0)" } ?? "—", label: Text("\(Text("Recovery")) · \(Text("of 100"))"), fraction: value.map { Double($0) / 100 }, appearance: appearance)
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
        EqualHeightGrid(items: details, id: \.self, columns: dynamicTypeSize.isAccessibilitySize ? 1 : 2) { detail in
                DomainValueCard(title: Text(verbatim: detail.label), value: detail.value,
                                icon: detail.trend == "up" ? "arrow.up.right" : detail.trend == "down" ? "arrow.down.right" : appearance.icon,
                                appearance: appearance, note: detail.note,
                                dateLabel: LatestDating.shortDate(detail.asOf, today: today))
        }
        .equalCardHeaders(!dynamicTypeSize.isAccessibilitySize)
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
                    readinessChartView(title: c.label, unit: nil, color: chartColor(c))
                } else if c.stacked == true {
                    sleepStagesChartView(title: c.label, unit: c.unit)
                } else if let metric = c.metric {
                    metricChartView(title: c.label, unit: c.unit, metric: metric, series: pointsByChart[c] ?? [], axis: axisByChart[c], color: chartColor(c), isBar: c.type == "bar")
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
                SleepNight.unspecifiedStage: Color.dsSleepUnspecified,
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
            SleepStageLegend(hasUnspecified: points.contains { $0.stage == SleepNight.unspecifiedStage && $0.hours > 0 })
        }
    }

    @ViewBuilder
    private func metricChartView(title: String, unit: String?, metric: String, series: [DataPoint],
                                 axis: DashboardChartScale.AxisHint?, color: Color, isBar: Bool) -> some View {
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
                isBar: isBar,
                axis: axis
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

    private var emptyRange: some View {
        Text("No data in this range.")
            .font(.dsCaption)
            .foregroundStyle(Color.dsHorizonTextSecondary)
    }

    private var chartPlaceholder: some View {
        Group {
            if isLoading {
                ProgressView().accessibilityLabel("Loading")
            } else {
                emptyRange
            }
        }
        .frame(maxWidth: .infinity, minHeight: 100)
    }

    private var stagePoints: [SleepStageChartPoint] {
        var out: [SleepStageChartPoint] = []
        for n in sleepNights {
            guard let date = Self.chartDate(n.date) else { continue }
            // Same stack as SleepView, including the coarse unspecified band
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

    /// `quiet` leaves the shown section and charts in place, also when a request fails.
    private func load(quiet: Bool = false) async {
        let quiet = quiet && !isLoading && section != nil && chartError == nil
        let requestGeneration = UUID()
        chartLoadGeneration = requestGeneration
        if !quiet { isLoading = true }
        // Only the newest generation owns the spinner, including on early return.
        defer { if requestGeneration == chartLoadGeneration { isLoading = false } }
        loadError = nil
        chartError = nil
        async let overview: Void = loadRecoveryOverview(generation: requestGeneration, quiet: quiet)
        do {
            let s = try await ServerClient.shared.section(sectionKey)
            guard !Task.isCancelled, requestGeneration == chartLoadGeneration else { return }
            if quiet {
                pointsByChart = SectionChart.carry(pointsByChart, to: s.charts)
                axisByChart = SectionChart.carry(axisByChart, to: s.charts)
            }
            self.section = s
            lastLoadedAt = Date()
            await loadCharts(for: s, days: days, generation: requestGeneration, quiet: quiet)
        } catch {
            // Cancelled loads are ignored; the spinner is reset below.
            if requestGeneration == chartLoadGeneration, !Task.isCancelled,
               let mapped = DashboardError.make(error) {
                loadError = mapped
            }
        }
        await overview
    }

    private func loadRecoveryOverview(generation: UUID, quiet: Bool) async {
        let value = try? await ServerClient.shared.healthBriefing()
        guard !Task.isCancelled, generation == chartLoadGeneration else { return }
        if value != nil || !quiet { recoveryBriefing = value }
    }

    private func loadChartsForSelectedRange() async {
        guard let section else { return }
        let requestGeneration = UUID()
        chartLoadGeneration = requestGeneration
        isLoading = true
        defer { if requestGeneration == chartLoadGeneration { isLoading = false } }
        chartError = nil
        failedCharts = [:]
        pointsByChart = [:]
        axisByChart = [:]
        sleepNights = []
        readinessHistory = []
        await loadCharts(for: section, days: days, generation: requestGeneration)
    }

    /// Sum type for the chart-data fetcher results. Sendable so it travels
    /// cleanly through TaskGroup under Swift 6 strict concurrency.
    private enum ChartChunk: Sendable {
        case readiness([ReadinessPoint])
        case sleepStages([SleepNight])
        case metric(SectionChart, MetricDataResponse)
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
    private func loadCharts(for s: SectionResponse, days: Int, generation: UUID, quiet: Bool = false) async {
        // "The last N days" is resolved by the server in the account time
        // zone (`days=N`, health_dashboard #350), not from the device date.
        await withTaskGroup(of: ChartChunk?.self) { group in
            var quietError: DashboardError?
            for chart in s.charts {
                if chart.virtual == true {
                    group.addTask {
                        do { return .readiness(try await ServerClient.shared.readinessHistory(days: days)) }
                        catch { return .failed(DashboardError.make(error)) }
                    }
                } else if chart.stacked == true {
                    group.addTask {
                        do { return .sleepStages(try await ServerClient.shared.sleepNights(days: days)) }
                        catch { return .failed(DashboardError.make(error)) }
                    }
                } else if let metric = chart.metric {
                    group.addTask {
                        do {
                            let resp = try await ServerClient.shared.metricData(
                                name: metric, days: days, bucket: "day", aggregation: chart.agg
                            )
                            return .metric(chart, resp)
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
                case .metric(let chart, let resp):
                    pointsByChart[chart] = resp.points ?? []
                    axisByChart[chart] = DashboardChartScale.AxisHint(min: resp.axisMin, max: resp.axisMax).nonEmpty
                case .failed(let error):            if quiet { quietError = error ?? quietError } else if let error { chartError = error }
                case .none:                         break
                }
            }
            // Shown charts outlive a failed quiet refresh; one with nothing to
            // show still needs its error and Retry.
            failedCharts = quietError.map { error in
                Dictionary(s.charts.filter(hasNoData).map { ($0, error) }, uniquingKeysWith: { first, _ in first })
            } ?? [:]
        }
    }

    private func hasNoData(_ chart: SectionChart) -> Bool {
        if chart.virtual == true { return readinessHistory.isEmpty }
        if chart.stacked == true { return sleepNights.isEmpty }
        return chart.metric != nil && pointsByChart[chart] == nil
    }

    // MARK: - Helpers

    /// Section APIs return day buckets as ISO date strings. Feeding those
    /// strings directly to Charts makes X categorical and produces one
    /// overlapping label per sample. Date values preserve the real time axis.
    private static func chartDate(_ raw: String) -> Date? {
        try? Date(raw, strategy: .iso8601.year().month().day())
    }

    /// Chart colour as a dynamic DS token (CO-8): never raw server sRGB.
    private func chartColor(_ chart: SectionChart) -> Color {
        DashboardChartColor.resolve(token: chart.colorToken, hex: chart.color) ?? appearance.accent
    }
}

/// Maps a section chart's colour to a `Color.ds*` token so charts follow the
/// design system and switch with dark mode. A semantic `color_token` from the
/// server wins; otherwise the hex values the server ships today map to their
/// token. Anything else returns nil and the caller uses the domain accent.
enum DashboardChartColor {
    enum Token: String, CaseIterable {
        case heart, cardio, activity, sleep, readiness, warn, good, danger
    }

    static func token(semantic: String?, hex: String?) -> Token? {
        if let semantic = semantic?.lowercased(), let token = Token(rawValue: semantic) { return token }
        guard let hex = hex?.lowercased() else { return nil }
        return hexTokens[hex]
    }

    static func resolve(token semantic: String?, hex: String?) -> Color? {
        token(semantic: semantic, hex: hex).map(color(for:))
    }

    static func color(for token: Token) -> Color {
        switch token {
        case .heart: return .dsHeart
        case .cardio: return .dsCardio
        case .activity: return .dsActivity
        case .sleep: return .dsSleep
        case .readiness: return .dsReadiness
        case .warn: return .dsWarn
        case .good: return .dsGood
        case .danger: return .dsDanger
        }
    }

    /// Light and dark hex values of `internal/ui/sections.go` and the web
    /// palette, mapped to the nearest token by hue.
    private static let hexTokens: [String: Token] = [
        "#e11d48": .heart, "#fb7185": .heart,
        "#f97316": .warn, "#fb923c": .warn, "#d97706": .warn, "#fbbf24": .warn,
        "#0ea5e9": .cardio, "#38bdf8": .cardio, "#06b6d4": .cardio, "#22d3ee": .cardio,
        "#2563eb": .cardio, "#60a5fa": .cardio, "#0284c7": .cardio,
        "#059669": .activity, "#34d399": .activity, "#10b981": .activity,
        "#7c3aed": .sleep, "#a78bfa": .sleep, "#8b5cf6": .sleep,
    ]
}
