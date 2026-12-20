import SwiftUI
import Charts

/// Presentation of the server's `/api/sleep/nights` rows. Every number comes
/// from the server; a missing value renders as "—" or is hidden.
extension SleepNight {
    /// Chart series key of the unstaged band. It is a stable identifier, not
    /// the label: the legend shows "Unspecified sleep", so the band no longer
    /// reuses the word of the Sleep tab and the "Sleep time" card.
    static let unspecifiedStage = "Unspecified"

    /// Stage segments in stack order (Deep → Core → REM → Unspecified →
    /// Awake), skipping stages the server did not report for this night. The
    /// unspecified band sits next to Awake so it reads as "still real sleep,
    /// just not classified" rather than mixed in with the stage stack.
    var stageSegments: [(stage: String, hours: Double)] {
        let all: [(String, Double?)] = [
            ("Deep", deepHours), ("Core", coreHours), ("REM", remHours),
            (Self.unspecifiedStage, unspecifiedHours), ("Awake", awakeHours),
        ]
        return all.compactMap { stage, hours in hours.map { (stage, $0) } }
    }

    var hasUnspecified: Bool { (unspecifiedHours ?? 0) > 0 }

    /// True only when the server explicitly says stages were not measured.
    var stagesNotMeasured: Bool { stagesMeasured == false }

    /// Stage rows of the "Sleep structure" card: only the values the server
    /// sent. A source without stage tracking gets no Deep/REM/Core rows (the
    /// server omits them), so the card never shows "—" stages next to the
    /// "stages not measured" hint.
    var structureStages: [(key: String, hours: Double)] {
        let all: [(String, Double?)] = [
            ("Deep", deepHours), ("REM", remHours), ("Core", coreHours),
            (Self.unspecifiedStage, hasUnspecified ? unspecifiedHours : nil), ("Awake", awakeHours),
        ]
        return all.compactMap { key, hours in hours.map { (key, $0) } }
    }

    /// The newest night of a server series, whatever order it arrived in.
    static func latest(in nights: [SleepNight]) -> SleepNight? {
        nights.max { $0.date < $1.date }
    }

    /// Result of the `latest=1` request behind the last-night cards.
    enum LatestLookup: Sendable {
        case loaded(SleepNight?)
        case failed
    }

    /// The night the last-night cards show. The server's newest night wins;
    /// when that request failed the newest night of the range still is the
    /// newest night, and without either the previous one stays on screen.
    static func lastNight(latest: LatestLookup, series: [SleepNight], previous: SleepNight?) -> SleepNight? {
        let newestInRange = Self.latest(in: series)
        switch latest {
        case .loaded(let night):
            guard let night else { return newestInRange }
            guard let newestInRange, newestInRange.date > night.date else { return night }
            return newestInRange
        case .failed:
            return newestInRange ?? previous
        }
    }

    /// The server-selected device, verbatim; nil when absent or blank.
    var displayedSource: String? {
        guard let source, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return source
    }
}

enum SleepPresentation {
    static let placeholder = "—"

    /// Server efficiency as "N%"; "—" when the night is not eligible.
    static func efficiencyText(_ efficiency: Double?) -> String {
        guard let efficiency, efficiency.isFinite else { return placeholder }
        return "\(Int(efficiency.rounded()))%"
    }

    /// Gauge fill for the server's percent; nil hides the arc.
    static func efficiencyFraction(_ efficiency: Double?) -> Double? {
        guard let efficiency, efficiency.isFinite else { return nil }
        return min(1, max(0, efficiency / 100))
    }

    /// What the Sleep hero gauge shows.
    struct Hero: Equatable {
        let value: String
        let caption: String
        /// Ring fill; nil without a server norm (no invented reference).
        let fraction: Double?
        let accessibilityLabel: String
    }

    /// The server comparison, only when it is about the shown night and carries both numbers.
    /// Minutes outside one day are not a night's duration or gap; such a
    /// response is treated as unavailable rather than trusted. A comparison
    /// taken from another device than the shown night is not used either, so
    /// the hero never mixes one device's duration with another's cards (the
    /// server screen's `heroDeviceDiffers` rule).
    static func usableComparison(_ comparison: SleepComparisonResponse?, night: String,
                                 nightSource: String? = nil) -> (duration: Int, reference: Int, delta: Int)? {
        let day = 0...(24 * 60)
        guard let c = comparison, c.wakeDate == night, c.status == "available",
              let duration = c.durationMinutes, day.contains(duration),
              let reference = c.referenceMinutes, reference > 0, day.contains(reference) else { return nil }
        if let theirs = c.source?.trimmingCharacters(in: .whitespaces), !theirs.isEmpty,
           let ours = nightSource?.trimmingCharacters(in: .whitespaces), theirs != ours { return nil }
        let delta = c.deltaMinutes ?? (duration - reference)
        guard (-(24 * 60)...(24 * 60)).contains(delta) else { return nil }
        return (duration, reference, delta)
    }

    /// "42 min less than usual" / "about as usual" / "35 min more than usual".
    /// The gap is the server's `delta_minutes` as sent: the app adds no
    /// tolerance band of its own, so only a zero gap reads "about as usual".
    static func deltaCaption(_ delta: Int) -> String {
        if delta == 0 { return String(localized: "about as usual") }
        let amount = minutesText(abs(delta))
        return delta < 0 ? String(localized: "\(amount) less than usual") : String(localized: "\(amount) more than usual")
    }

    /// Ring fill for duration against the server's norm, 0...1.
    static func durationFraction(duration: Int, reference: Int) -> Double? {
        guard reference > 0 else { return nil }
        return min(1, max(0, Double(duration) / Double(reference)))
    }

    /// Hero for the shown night. Without a usable comparison it is the night's
    /// own duration labelled "Sleep time" and no ring, never "no data".
    static func hero(night: SleepNight, comparison: SleepComparisonResponse?) -> Hero {
        if let cmp = usableComparison(comparison, night: night.date, nightSource: night.source) {
            let value = minutesText(cmp.duration)
            let caption = deltaCaption(cmp.delta)
            return Hero(value: value, caption: caption,
                        fraction: durationFraction(duration: cmp.duration, reference: cmp.reference),
                        accessibilityLabel: String(localized: "Sleep \(value), \(caption)"))
        }
        let value = hours(night.asleepHours)
        return Hero(value: value, caption: String(localized: "Sleep time"), fraction: nil,
                    accessibilityLabel: String(localized: "Sleep time \(value)"))
    }

    /// Whole minutes as "Xh Ym" / "Ym".
    static func minutesText(_ minutes: Int) -> String {
        hours(Double(minutes) / 60)
    }

    /// Hours as "Xh Ym" / "Ym", localized via the "%lldh %lldm" / "%lldm"
    /// catalog keys; "—" when the server sent no value.
    static func hours(_ hours: Double?) -> String {
        guard let hours, hours.isFinite else { return placeholder }
        let totalMin = Int((hours * 60).rounded())
        let h = totalMin / 60
        let m = totalMin % 60
        if h > 0 {
            return String(localized: "\(h)h \(m)m")
        }
        return String(localized: "\(m)m")
    }
}

/// Flattened (date, stage, hours) point used for stacked-bar plotting. Swift
/// Charts stacks BarMark automatically when foregroundStyle(by:) is set.
private struct SleepStagePoint: Identifiable {
    let id = UUID()
    let date: Date
    let stage: String
    let hours: Double
}

struct SleepView: View {
    var body: some View { NavigationStack { SleepContent() } }
}

struct SleepContent: View {
    @Observable
    final class Session {
        let todayInsights = TodayInsightsController()
        let reads = RefreshGate()
        var nights: [SleepNight] = []
        var lastNight: SleepNight?
        var serverToday: String?
        var comparison: SleepComparisonResponse?
        var days: Int = 30
        var isLoading = false
        var loadError: DashboardError?
        var lastLoadedAt: Date?
        let screen = SleepScreenController()
        let builtInLoads = SleepBuiltInLoads()
    }

    @State private var session: Session
    private let inline: Bool

    init(session: Session = Session(), inline: Bool = false) {
        _session = State(initialValue: session)
        self.inline = inline
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var screenExplanation: ScreenExplanationTarget?

    var body: some View {
        Group {
            if inline {
                page
            } else {
                DashboardViewport { contentWidth in
                    ZStack(alignment: .top) {
                        DomainBackdrop(appearance: .sleep)
                            .ignoresSafeArea()

                        ScrollView {
                            page
                                .frame(width: contentWidth, alignment: .leading)
                                .padding(.top, .dsSpacing)
                                .dsTabBarPadding()
                                .frame(maxWidth: .infinity)
                        }
                        .domainScrollViewport(.sleep)
                        .accessibilityIdentifier("sleep-scroll")
                    }
                }
                .toolbar(.hidden, for: .navigationBar)
            }
        }
        .refreshAfterSync(manual: {
            async let content: Void = session.screen.refresh(builtIn: session.builtInLoads, load: load)
            async let insights: Void = session.todayInsights.refresh()
            _ = await (content, insights)
        }) {
            async let content: Void = session.screen.refresh(builtIn: session.builtInLoads, fresh: true) { await load(quiet: true) }
            if !ViewerMode.isOn { await session.todayInsights.refresh() }
            await content
        }
        .task { await MetricNameStore.shared.ensureLoaded() }
        .task {
            session.screen.start()
            await session.screen.refresh(builtIn: session.builtInLoads, load: load)
        }
        .onChange(of: session.screen.isShowingServerScreen) { _, showing in
            // The server screen went away (disabled, 404, access lost and
            // purged): the built-in content takes over and needs its data.
            if SleepScreenController.needsBuiltInLoad(showingServerScreen: showing, hasData: hasData,
                                                      needsRefresh: session.builtInLoads.needsRefresh) {
                Task { await session.builtInLoads.run(load) }
            }
        }
        .sheet(item: $screenExplanation) { ExplanationSheet(key: $0.key, date: $0.date) }
        .insightLifecycle(session.todayInsights)
    }

    private var page: some View {
        DashboardStack(alignment: .center, spacing: .dsSpacingLg) {
            if let (response, savedAt) = session.screen.renderable {
                serverScreen(response, savedAt: savedAt)
            } else {
                if let loadError = session.loadError, hasData {
                    SyncRefreshBanner(message: loadError.message, detail: loadError.detail, lastLoadedAt: session.lastLoadedAt, needsSettings: loadError.needsSettings) {
                        Task { await load() }
                    }
                }
                if let last = session.lastNight {
                    VStack(spacing: .dsSpacingLg) {
                        DomainPageHeader(title: String(localized: "Sleep"),
                                         date: LatestDating.isToday(last.date, today: session.serverToday) ? nil : last.date)
                        let hero = SleepPresentation.hero(night: last, comparison: session.comparison)
                        DomainGauge(value: hero.value, label: Text(verbatim: hero.caption),
                                    fraction: hero.fraction, appearance: .sleep)
                            .accessibilityLabel(hero.accessibilityLabel)
                            .accessibilityValue("")
                            .accessibilityIdentifier("domain-hero-sleep")
                    }.domainHero(.sleep)
                    sleepHero(last)
                    SleepExplanationEntry(date: last.date).dashboardCard()
                    DomainInsightSection(controller: session.todayInsights, slot: "sleep", appearance: .sleep).dashboardCard()
                    sleepStructureCard(last)
                    if last.displayedSource != nil || last.stagesNotMeasured {
                        sourceCard(last)
                    }
                    chartCard
                } else {
                    DomainPageHeader(title: String(localized: "Sleep"))
                        .domainHero(.sleep)
                    DomainInsightSection(controller: session.todayInsights, slot: "sleep", appearance: .sleep)
                    if session.isLoading {
                        DashboardLoadingBlock()
                    } else if let err = session.loadError {
                        DashboardErrorBlock(error: err) { Task { await load() } }
                    } else {
                        DashboardEmptyBlock(message: "No sleep data yet.", symbol: "moon.zzz")
                    }
                }
            }
        }
    }

    // MARK: - Server-driven screen

    @ViewBuilder
    private func serverScreen(_ response: ScreenResponse, savedAt: Date?) -> some View {
        DomainPageHeader(title: response.title ?? String(localized: "Sleep"),
                         date: SleepScreenController.headerDate(response, savedAt: savedAt))
            .domainHero(.sleep)
        if let savedAt = session.screen.host.cachedSavedAt {
            SyncRefreshBanner(message: String(localized: "Showing previous data. Pull to refresh."), lastLoadedAt: savedAt) {
                Task { await session.screen.refresh() }
            }
        }
        if response.renderableBlocks.isEmpty && !response.hasRenderableHero && response.panels.isEmpty {
            DomainInsightSection(controller: session.todayInsights, slot: "sleep", appearance: .sleep)
            DashboardEmptyBlock(message: "No sleep data yet.", symbol: "moon.zzz")
        }
        ScreenContentView(response: response, insight: { slot in
            slot == "sleep" ? AnyView(DomainInsightSection(controller: session.todayInsights, slot: "sleep", appearance: .sleep)) : nil
        }, onAction: { screenExplanation = ScreenExplanationTarget($0) })
    }

    // MARK: - Last night

    @ViewBuilder
    private func sleepHero(_ n: SleepNight) -> some View {
        VStack(spacing: .dsSpacing) {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: .dsSpacingSm)) : AnyLayout(HStackLayout(spacing: .dsSpacingSm))
            layout {
                if n.efficiency != nil {
                    DomainValueCard(title: "Sleep efficiency", value: SleepPresentation.efficiencyText(n.efficiency), icon: "gauge.medium", appearance: .sleep)
                }
                DomainValueCard(title: "Awake", value: SleepPresentation.hours(n.awakeHours), icon: "wake", appearance: .sleep)
            }.fixedSize(horizontal: false, vertical: true).equalCardHeaders(!dynamicTypeSize.isAccessibilitySize)
        }
    }

    private func sleepStructureCard(_ n: SleepNight) -> some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            Label("Sleep structure", systemImage: "chart.bar.fill")
                .font(.dsBody.weight(.semibold))
                .foregroundStyle(Color.dsHorizonText)

            // Bands are drawn in proportion to each other: a layout scale over
            // the server's stage hours, not a derived sleep value.
            let bands: [(hours: Double, color: Color)] = [
                (n.deepHours ?? 0, Color.dsSleep), (n.remHours ?? 0, Color.dsCardio),
                (n.coreHours ?? 0, Color.dsSleepStageCore), (n.unspecifiedHours ?? 0, Color.dsSleepUnspecified),
                (n.awakeHours ?? 0, Color.dsSleepStageAwake),
            ].filter { $0.hours > 0 }
            GeometryReader { geometry in
                let availableWidth = max(0, geometry.size.width)
                let scale = bands.map(\.hours).reduce(0, +)
                HStack(spacing: 0) {
                    ForEach(Array(bands.enumerated()), id: \.offset) { _, band in
                        sleepBand(band.hours, duration: scale, availableWidth: availableWidth, color: band.color)
                    }
                }
                .frame(width: geometry.size.width, height: 24, alignment: .leading)
                .background(Color.dsHorizonSurfaceTint)
                .clipShape(Capsule())
            }
            .frame(height: 24)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), alignment: .leading), count: dynamicTypeSize >= .xxxLarge ? 1 : 2), alignment: .leading, spacing: .dsSpacingSm) {
                ForEach(n.structureStages, id: \.key) { stage in
                    sleepStageLabel(SleepStageLegend.label(for: stage.key), value: stage.hours,
                                    color: SleepStageLegend.color(for: stage.key))
                }
            }
        }
        .padding(.dsSpacing)
        .horizonSurface()
    }

    private func sleepBand(_ value: Double, duration: Double, availableWidth: CGFloat, color: Color) -> some View {
        Rectangle()
            .fill(color)
            .frame(width: availableWidth * value / max(duration, 0.01))
    }

    private func sleepStageLabel(_ label: String, value: Double?, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(verbatim: label).font(.dsCaption).fixedSize(horizontal: false, vertical: true)
            }
            Text(SleepPresentation.hours(value))
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
        }
        .foregroundStyle(Color.dsHorizonText)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Chart

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            VStack(alignment: .leading, spacing: .dsSpacingSm) {
                Text("Trend")
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("sleep-trend-title")
                    .font(.dsBody.weight(.semibold))
                    .foregroundStyle(Color.dsHorizonText)
                SleepRangePicker(days: $session.days) {
                    Task { await load() }
                }
            }

            Chart(stagePoints) { p in
                BarMark(
                    x: .value("Date", p.date, unit: .day, calendar: MetricDateWindow.calendar),
                    y: .value("Hours", p.hours),
                    width: .ratio(0.8)
                )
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
            .chartXAxis {
                dashboardDateAxis(ticks: DashboardChartAxis.ticks(stagePoints.map(\.date),
                                                                  accessibilitySize: dynamicTypeSize.isAccessibilitySize,
                                                                  centered: true))
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, 4, 8, 12]) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(Color.dsHorizonBorder)
                    AxisValueLabel()
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                }
            }
            .dashboardYAxisUnit(String(localized: "Hours"))
            .dynamicTypeSize(...DashboardChartAxis.labelSizeLimit)
            .frame(height: 220)
            .dashboardChartAccessibility(DashboardChartAccessibility(
                title: String(localized: "Trend"), unit: String(localized: "Hours"),
                series: SleepStageName.series(stagePoints.map { ($0.date, $0.stage, $0.hours) }),
                isContinuous: false,
                latestDescription: session.nights.last.map { night in
                    night.stageSegments
                        .map { "\(SleepStageName.localized($0.stage)) \(SleepPresentation.hours($0.hours))" }
                        .joined(separator: ", ")
                }
            ))
            .accessibilityIdentifier("sleep-trend-chart")
            .overlay {
                // Last night exists, but this range has no nights: keep the
                // range picker so a longer range can still be chosen.
                if session.nights.isEmpty && !session.isLoading {
                    DashboardEmptyBlock(message: "No sleep data yet.", symbol: "moon.zzz", minHeight: 160)
                }
            }

            VStack(alignment: .leading, spacing: .dsSpacingSm) {
                if dynamicTypeSize.isAccessibilitySize,
                   let first = stagePoints.first?.date, let last = stagePoints.last?.date {
                    Text(verbatim: DisplayFormat.dayRange(from: first, to: last))
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Last \(session.days) days")
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)

                SleepStageLegend(hasUnspecified: session.nights.contains { $0.hasUnspecified }, nightStyle: false)
            }
        }
        .padding(.dsSpacing)
        .horizonSurface()
    }

    private var stagePoints: [SleepStagePoint] {
        var out: [SleepStagePoint] = []
        out.reserveCapacity(session.nights.count * 5)
        for n in session.nights {
            guard let date = try? Date(n.date, strategy: .iso8601.year().month().day()) else { continue }
            for segment in n.stageSegments {
                out.append(.init(date: date, stage: segment.stage, hours: segment.hours))
            }
        }
        return out
    }

    // MARK: - Source

    /// Tiny "data from <device>" footer under the last-night card. The device
    /// is the server's selection (`source`), shown verbatim.
    private func sourceCard(_ night: SleepNight) -> some View {
        // "Stages not measured" hint surfaces when the picked source for the
        // last night reported coarse asleep time but no per-stage breakdown
        // — RingConn, iPhone Sleep Schedule, older Apple Watch. Makes it
        // obvious to a two-device user *why* the night's chart row looks
        // different from their staged Watch nights. Stays hidden for
        // normal Apple-Watch-with-stages nights.
        let noStages = night.stagesNotMeasured
        // Three columns break mid-word at accessibility sizes; stack them.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: .dsSpacingXs))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            if let source = night.displayedSource {
                HStack(spacing: 8) {
                    Image(systemName: sourceIcon(for: source))
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .frame(minWidth: 18)
                        .accessibilityHidden(true)
                    Text("Source")
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                }
                Text(verbatim: source)
                    .font(.dsCaption.weight(.medium))
                    .foregroundStyle(Color.dsHorizonText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if noStages {
                Text("· stages not measured")
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
        }
        .accessibilityElement(children: .combine)
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonSurface(cornerRadius: 14)
    }

    private func sourceIcon(for source: String) -> String {
        let s = source.lowercased()
        if s.contains("watch") || s.contains("ultra") { return "applewatch" }
        if s.contains("ring") { return "circle.dashed" }
        if s.contains("iphone") { return "iphone" }
        return "applewatch"
    }

    // MARK: - Load

    private var hasData: Bool { session.lastNight != nil || !session.nights.isEmpty }

    private func load() async { await load(quiet: false) }

    private func load(quiet: Bool) async {
        guard !Task.isCancelled else { return }
        LoadTrace.event("sleep.builtIn load start")
        if InsightFixtures.enabled {
            session.nights = InsightFixtures.sleepNights(days: session.days)
            session.lastNight = SleepNight.latest(in: InsightFixtures.sleepNights(days: 90))
            return
        }
        guard let generation = await session.reads.begin(automatic: quiet) else { return }
        if !quiet { session.isLoading = true }
        // Only the newest generation owns the spinner, including on early return.
        defer {
            if generation == session.reads.current { session.isLoading = false }
            session.reads.finish(generation)
        }
        if !quiet { session.loadError = nil }

        do {
            // The server resolves "the last N days" in the account time zone
            // and returns the newest night however old (`latest=1`), so the
            // last-night cards never depend on the selected range.
            async let rangeTask = ServerClient.shared.sleepNights(days: session.days)
            // The latest lookup only feeds the last-night cards: its failure
            // must not hide a range that loaded.
            async let todayTask: String? = (try? await ServerClient.shared.healthBriefing())?.effectiveToday
            async let latestTask = ServerClient.shared.latestSleepNight()
            let series = try await rangeTask
            let latest: SleepNight.LatestLookup
            var latestError: Error?
            do { latest = .loaded(try await latestTask) }
            catch {
                latest = .failed
                latestError = error
            }
            let today = await todayTask
            guard !Task.isCancelled, generation == session.reads.current else { return }
            let night = SleepNight.lastNight(latest: latest, series: series, previous: session.lastNight)
            // Every load (appearing, pull-to-refresh, retry) refetches the
            // comparison for the night it will show, and publishes it together
            // with that night: a revised night is never shown against the old
            // comparison. A failed fetch falls back to the night's own duration;
            // a superseded or cancelled load writes nothing.
            var fetched: SleepComparisonResponse?
            if let date = night?.date {
                fetched = try? await ServerClient.shared.sleepComparison(date: date)
                guard !Task.isCancelled, generation == session.reads.current else { return }
            }
            if let today { session.serverToday = today }
            session.loadError = nil
            if quiet, let latestError, DashboardError.shouldPublish(latestError, quiet: quiet, hasData: night != nil) {
                session.loadError = DashboardError.make(latestError)
            }
            session.nights = series
            session.lastNight = night
            session.comparison = fetched
            session.isLoading = false
            session.lastLoadedAt = Date()
        } catch {
            guard !Task.isCancelled, generation == session.reads.current,
                  let mapped = DashboardError.make(error) else { return }
            if DashboardError.shouldPublish(error, quiet: quiet, hasData: hasData) { session.loadError = mapped }
        }
    }
}

extension SleepScreenController {
    /// Refresh for appearing and pull-to-refresh (plan P6): the built-in
    /// loaders (night range, briefing, latest night) run only while the
    /// server screen is not shown. With no server screen yet they run beside
    /// the screen request so the built-in content is not held up; when a
    /// shown server screen goes away on refresh, they run after it. A refresh
    /// that skips them marks the built-in data as needing a refresh.
    func refresh(builtIn: SleepBuiltInLoads, fresh: Bool = false, load: @escaping @MainActor () async -> Void) async {
        if isShowingServerScreen {
            await host.refresh(quiet: fresh)
            if isShowingServerScreen { builtIn.skipped() } else { await builtIn.run(fresh: fresh, load) }
        } else {
            async let content: Void = builtIn.run(fresh: fresh, load)
            await host.refresh(quiet: fresh)
            await content
        }
    }

    /// The server screen stopped showing while the built-in content has
    /// nothing to show or was skipped by a refresh since it last loaded.
    /// A load already running is joined by `SleepBuiltInLoads.run`.
    static func needsBuiltInLoad(showingServerScreen: Bool, hasData: Bool, needsRefresh: Bool) -> Bool {
        !showingServerScreen && (!hasData || needsRefresh)
    }
}

/// The Sleep tab's built-in loads started for the server screen's outcome
/// (appearing, pull-to-refresh, the server screen going away). They share
/// one load at a time, so two of these paths never send the same requests
/// twice. Appearance and manual loads can finish after leaving the tab.
@MainActor
final class SleepBuiltInLoads {
    /// Nothing loaded yet, or a refresh skipped the built-in load because the
    /// server screen was shown.
    private(set) var needsRefresh = true
    private var inFlight: Task<Void, Never>?

    /// Joins a running load. `fresh` asks for data newer than this call, so it
    /// waits for the running load and then loads again.
    func run(fresh: Bool = false, _ load: @escaping @MainActor () async -> Void) async {
        if let running = inFlight {
            await running.value
            guard fresh || running.isCancelled, !Task.isCancelled else { return }
            if let newer = inFlight, newer != running {
                await newer.value
                return
            }
        }
        guard !Task.isCancelled else { return }
        let task = Task { await load() }
        inFlight = task
        needsRefresh = false
        // Only an automatic refresh belongs to the polling task. Never
        // cancel an existing appearance or pull-to-refresh load we joined.
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            if fresh { task.cancel() }
        }
        if inFlight == task { inFlight = nil }
    }

    func skipped() { needsRefresh = true }
}

private struct SleepRangePicker: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var days: Int
    let didChange: () -> Void

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        layout {
            ForEach([7, 30, 90], id: \.self) { range in
                Button("\(range)d") { days = range }
                    .accessibilityIdentifier("sleep-range-\(range)")
                    .accessibilityAddTraits(range == days ? .isSelected : [])
                    .font(.dsCaption.weight(.semibold))
                    .foregroundStyle(range == days ? Color.dsHorizonBackground : Color.dsHorizonTextSecondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(range == days ? Color.dsSleep : Color.dsHorizonSurfaceTint, in: Capsule())
            }
        }
        .padding(3)
        .background(Color.dsHorizonSurfaceTint, in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.dsHorizonBorder, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chart range")
        .onChange(of: days) { _, _ in didChange() }
    }
}

#Preview {
    SleepView()
}
