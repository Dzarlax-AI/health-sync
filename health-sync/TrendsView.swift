import SwiftUI
import Charts

struct TrendsView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .largeTitle) private var scoreSize: CGFloat = 42
    @ScaledMetric(relativeTo: .headline) private var rowIconWidth: CGFloat = 24
    @State private var history: [ReadinessPoint] = []
    @State private var change: ReadinessChange?
    @State private var days = DashboardScreenRequest.trendsDays
    @State private var loadError: DashboardError?
    @State private var isLoading = false
    @State private var currentBriefing: BriefingResponse?
    @State private var reads = RefreshGate()
    /// Section catalogue from `/api/sections` (health_dashboard PR #90).
    /// nil = not loaded yet; empty = server returned no sections (treat
    /// like a transient failure and hide the list rather than rendering
    /// an empty card).
    @State private var sections: [SectionCatalogueEntry]?

    @State private var showsServerScreen = false
    @State private var screen = DashboardScreenRequest.trends.model(days: DashboardScreenRequest.trendsDays)

    var body: some View {
        NavigationStack {
            GeometryReader { viewport in
                let page = DashboardLayout(viewport: viewport.size.width, typeSize: dynamicTypeSize)
                ZStack(alignment: .top) {
                    Color.dsHorizonBackground.ignoresSafeArea()
                    DomainLandscape(appearance: .recovery)
                        .frame(height: 300)
                        .frame(maxWidth: .infinity, alignment: .top)
                        .ignoresSafeArea(edges: [.top, .horizontal])

                    ScrollView {
                        ServerScreenContainer(key: screen.key, params: screen.host.params, model: screen,
                                              appearance: .recovery, fallbackTitle: String(localized: "Trends"),
                                              showsServerScreen: $showsServerScreen) {
                            legacyContent
                        } empty: {
                            emptyReadiness.padding(.dsSpacing).horizonSurface()
                        }
                        .environment(\.dashboardTwoColumns, page.twoColumns)
                        .environment(\.trendsLayout, page)
                        .frame(width: page.splitToday && showsServerScreen ? page.available : page.width, alignment: .leading)
                        .padding(.top, .dsSpacing)
                        .dsTabBarPadding()
                        .frame(maxWidth: .infinity)
                    }
                    .modifier(NativeScreenLifecycle(model: screen, showsServerScreen: showsServerScreen,
                                                    hasData: !history.isEmpty || sections != nil) { loadImmediately in
                        if loadImmediately { await load() }
                    } refresh: { quiet in await load(quiet: quiet) })
                    .scrollViewport()
                    .accessibilityIdentifier("trends-scroll")
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private var legacyContent: some View {
        VStack(alignment: .leading, spacing: .dsSpacingLg) {
            TrendsPageHeader()
            readinessCard
            if let s = sections, !s.isEmpty {
                sectionList(s)
            }
        }
    }

    private var emptyReadiness: some View {
        DashboardEmptyBlock(message: "No readiness data yet.", symbol: "chart.xyaxis.line", minHeight: 160)
    }

    private var readinessCard: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            if isLoading && history.isEmpty {
                DashboardLoadingBlock(minHeight: 160)
            } else if let err = loadError {
                DashboardErrorBlock(error: err, minHeight: 160) { Task { await load() } }
            } else if history.isEmpty {
                emptyReadiness
            } else {
                readinessSummary

                VStack(alignment: .leading, spacing: .dsSpacingSm) {
                    VStack(alignment: .leading, spacing: .dsSpacingXs) {
                        Text("Readiness history")
                            .font(.dsSubhead)
                            .accessibilityAddTraits(.isHeader)
                            .foregroundStyle(Color.dsHorizonText)
                        Text("Last \(days) days")
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                    }
                    Picker("Readiness range", selection: $days) {
                        Text("7d").tag(7)
                        Text("30d").tag(30)
                        Text("90d").tag(90)
                    }
                    .pickerStyle(.segmented)
                    .tint(Color.dsHorizonAccent)
                    .onChange(of: days) { _, _ in
                        Task { await load() }
                    }
                }

                Chart(chartPoints, id: \.id) { p in
                    LineMark(
                        x: .value("Date", p.date),
                        y: .value("Score", p.score)
                    )
                    .foregroundStyle(Color.dsHorizonAccent)
                    .interpolationMethod(.catmullRom)
                    AreaMark(
                        x: .value("Date", p.date),
                        y: .value("Score", p.score)
                    )
                    .foregroundStyle(Color.dsHorizonAccent.opacity(0.16))
                }
                .chartYScale(domain: 0...100)
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .leading, values: [0, 50, 100]) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(Color.dsHorizonBorder)
                        AxisValueLabel()
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                    }
                }
                .dynamicTypeSize(...DashboardChartAxis.labelSizeLimit)
                .frame(height: 218)
                .dashboardChartAccessibility(DashboardChartAccessibility(
                    title: String(localized: "Readiness history"),
                    series: [.init(name: String(localized: "Readiness"),
                                   points: chartPoints.map { ($0.date, Double($0.score)) })]
                ))
                .accessibilityIdentifier("readiness-history-chart")

                HStack {
                    Text(rangeStartLabel)
                    Spacer()
                    Text(rangeEndLabel)
                }
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
            }
        }
        .padding(.dsSpacing)
        .horizonSurface()
    }

    private var readinessSummary: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: .dsSpacing))
            : AnyLayout(HStackLayout(alignment: .center, spacing: .dsSpacing))
        return layout {
            Text("\(latestReadinessScore)")
                .font(.system(size: scoreSize, weight: .bold, design: .rounded))
                .foregroundStyle(Color.dsHorizonAccent)
                .accessibilityLabel("Recovery")
                .accessibilityValue("\(latestReadinessScore)")
            VStack(alignment: .leading, spacing: 2) {
                Text(ReadinessPresentation.title(date: history.last?.date ?? "", today: serverToday))
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .accessibilityIdentifier("readiness-summary-title")
                if let date = history.last?.date, !LatestDating.isToday(date, today: serverToday) {
                    Text(ReadinessPresentation.dateCaption(date))
                        .font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                        .accessibilityIdentifier("readiness-summary-date")
                }
                if let readinessChangeExplanation {
                    Text(readinessChangeExplanation)
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("readiness-comparison")
                }
            }
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
            if let readinessBadge {
                DSStatusBadge(verbatim: readinessBadge.label, status: readinessBadge.status)
            }
        }
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, 12)
        .background(
            LinearGradient(
                colors: [Color.dsHorizonAccent.opacity(0.15), Color.dsHorizonAccent.opacity(0.05)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: .dsRadiusElevatedCard, style: .continuous))
    }

    /// The briefing's "today"; the device day only until the briefing arrives.
    private var serverToday: String {
        currentBriefing?.effectiveToday ?? MetricDateWindow.iso(Date(), timeZone: .current)
    }

    private var readinessChangeExplanation: String? {
        ReadinessPresentation.comparison(change: change, pointCount: history.count)
    }

    private var rangeStartLabel: String {
        formattedRangeDate(history.first?.date)
    }

    private var rangeEndLabel: String {
        formattedRangeDate(history.last?.date)
    }

    private var chartPoints: [(id: String, date: Date, score: Int)] {
        history.compactMap { point in
            guard let date = Self.chartDate(point.date) else { return nil }
            return (point.id, date, point.score)
        }
    }

    private func formattedRangeDate(_ value: String?) -> String {
        guard let value else { return "" }
        return ReadinessPresentation.dateCaption(value)
    }

    private static func chartDate(_ raw: String) -> Date? {
        MetricDateWindow.date(raw)
    }

    private var latestReadinessScore: Int {
        history.last?.score ?? 0
    }

    /// The label and band stay server-owned. It is hidden rather than
    /// re-derived locally when this range ends before today's briefing.
    private var readinessBadge: (label: String, status: DSStatusBadge.Status)? {
        guard let briefing = currentBriefing,
              briefing.date == history.last?.date,
              let label = briefing.readinessTodayLabel ?? briefing.readinessLabel,
              !label.isEmpty else {
            return nil
        }
        let band = briefing.readinessTodayBand ?? briefing.readinessBand
        let status: DSStatusBadge.Status = switch band?.lowercased() {
        case "optimal", "strong", "good": .good
        case "fair", "moderate", "medium": .warn
        case "low", "poor": .danger
        default: .neutral
        }
        return (label, status)
    }

    private func sectionList(_ entries: [SectionCatalogueEntry]) -> some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            Text("Explore your data")
                .font(.dsHeading.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(Color.dsHorizonText)
                .padding(.horizontal, .dsSpacing)
                .padding(.top, .dsSpacing)

            DashboardStack(alignment: .center, spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                    VStack(spacing: 0) {
                        if idx > 0 {
                            Divider().padding(.leading, 56)
                        }
                        navigationRow(entry)
                    }
                    .dashboardCard()
                }
            }
        }
        .horizonSurface()
    }

    /// Push to SectionDetailView — same view used from Today's Health
    /// overview, so both entry points show the rich (summary + KPIs +
    /// charts + "How it works") page.
    private func navigationRow(_ entry: SectionCatalogueEntry) -> some View {
        NavigationLink(destination: SectionDetailView(sectionKey: entry.key)) {
            HStack(alignment: .firstTextBaseline, spacing: .dsSpacing) {
                // A scaled column keeps a large glyph from covering the text.
                Image(systemName: sfSymbol(for: entry.icon))
                    .frame(width: rowIconWidth)
                    .foregroundStyle(tint(for: entry.key))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title).font(.dsSubhead).foregroundStyle(Color.dsHorizonText)
                    Text(entry.subtitle).font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .font(.dsCaption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .padding(.dsSpacing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("trends-section-\(entry.key)")
    }

    /// Maps the server's abstract icon token (`heart` / `activity` /
    /// `leaf` / future values) to an SF Symbol. Stays iOS-side because
    /// the choice of glyph is design, not translation — server should
    /// not need to know iOS' icon vocabulary. Unknown tokens fall back
    /// to a generic chart glyph so a server-added section still
    /// renders something recognisable in the row.
    private func sfSymbol(for icon: String) -> String {
        switch icon {
        case "heart":    return "heart.fill"
        case "activity": return "figure.run"
        case "leaf":     return "leaf.fill"
        case "moon":     return "moon.zzz"
        default:         return "chart.bar.fill"
        }
    }

    /// Tint colour per section key. Same iOS-side rationale as
    /// `sfSymbol(for:)` — design semantics rather than translation.
    /// The web dashboard maintains its own colour palette; iOS aligns
    /// where the DS tokens map naturally. Unknown keys → neutral accent.
    private func tint(for key: String) -> Color {
        switch key {
        case "cardio":   return .dsHeart
        case "activity": return .dsActivity
        case "recovery": return .dsSleep
        default:         return .dsAccent
        }
    }

    /// `quiet` leaves the shown history in place, also when the request fails.
    private func load(quiet: Bool = false) async {
        guard let requestGeneration = await reads.begin(automatic: quiet) else { return }
        if !quiet {
            isLoading = true
            loadError = nil
        }
        defer {
            if requestGeneration == reads.current { isLoading = false }
            reads.finish(requestGeneration)
        }
        // Readiness history is the primary data — its failure shows
        // the empty-state in the readiness card. The sections catalogue
        // is best-effort: a server too old to know `/api/sections`
        // 404s, and we just hide the list rather than blocking the
        // whole tab.
        do {
            async let historyTask = ServerClient.shared.readinessHistoryResponse(days: days)
            async let briefingTask: BriefingResponse? = try? ServerClient.shared.healthBriefing()
            let (history, briefing) = try await (historyTask, briefingTask)
            guard !Task.isCancelled, requestGeneration == reads.current else { return }
            loadError = nil
            self.history = history.points
            change = history.change
            if briefing != nil || !quiet { currentBriefing = briefing }
        } catch {
            // A superseded or cancelled load is not a failure.
            // Fall through so `isLoading` is still reset for this generation.
            if requestGeneration == reads.current, !Task.isCancelled,
               DashboardError.shouldPublish(error, quiet: quiet, hasData: !history.isEmpty),
               let mapped = DashboardError.make(error) {
                loadError = mapped
            }
        }
        guard !Task.isCancelled, requestGeneration == reads.current else { return }
        if let s = try? await ServerClient.shared.sections() {
            guard !Task.isCancelled, requestGeneration == reads.current else { return }
            sections = s.sections
        }
    }
}

private struct TrendsPageHeader: View {
    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingXs) {
            Text("Trends")
                .font(.system(.largeTitle, design: .rounded).weight(.bold))
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(Color.dsHorizonText)
            Text("Your health over time")
                .font(.dsBody)
                .foregroundStyle(Color.dsHorizonTextSecondary)
        }
    }
}

#Preview {
    TrendsView()
}
