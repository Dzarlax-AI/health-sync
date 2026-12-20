import SwiftUI
import Charts

@MainActor
@Observable
final class EnergyDataController {
    private(set) var briefing: BriefingResponse?
    private(set) var history: EnergyHistoryResponse?
    private(set) var historyFailed = false
    private(set) var briefingFailed = false
    private var generation = UUID()
    private var lastAttemptContext: String?
    private let sleep: @MainActor () async throws -> Void
    private let loadBriefing: @MainActor () async throws -> BriefingResponse
    private let loadHistory: @MainActor () async throws -> EnergyHistoryResponse
    private let context: @MainActor () throws -> String

    /// Days of energy history requested from the server. The card title says
    /// "14 days", so the app asks for exactly that window and draws every
    /// point the server returns instead of slicing a longer series.
    static let historyDays = 14

    init(loadBriefing: @escaping @MainActor () async throws -> BriefingResponse = { try await ServerClient.shared.healthBriefing() },
         loadHistory: @escaping @MainActor () async throws -> EnergyHistoryResponse = {
             try await ServerClient.shared.energyHistory(days: EnergyDataController.historyDays)
         },
         context: @escaping @MainActor () throws -> String = { try ServerClient.shared.dashboardContext() },
         sleep: @escaping @MainActor () async throws -> Void = { try await Task.sleep(for: .seconds(60)) }) {
        self.loadBriefing = loadBriefing
        self.loadHistory = loadHistory
        self.context = context
        self.sleep = sleep
    }

    /// Observe day/account/language changes without coupling loads to AI arrival.
    func run(loadImmediately: Bool = true) async {
        if loadImmediately || (try? context()) != lastAttemptContext { await refresh() }
        while !Task.isCancelled {
            do { try await sleep() } catch { return }
            guard !Task.isCancelled else { return }
            if (try? context()) != lastAttemptContext { await refresh() }
        }
    }

    /// `quiet` keeps the shown values of the same day and account until new ones
    /// arrive, also when the request fails.
    func refresh(quiet: Bool = false) async {
        let id = UUID()
        generation = id
        let identity = try? context()
        if !quiet || identity == nil || identity != lastAttemptContext {
            // Do not display a prior day's reserve as the current reserve.
            briefing = nil
            history = nil
            briefingFailed = false
            historyFailed = false
        }
        lastAttemptContext = identity
        async let a: Void = refreshBriefing(id: id, identity: identity)
        async let b: Void = refreshHistory(id: id, identity: identity)
        _ = await (a, b)
    }

    private func isCurrent(_ id: UUID, _ identity: String?) -> Bool {
        !Task.isCancelled && id == generation && (try? context()) == identity
    }

    private func refreshBriefing(id: UUID, identity: String?) async {
        do {
            let value = try await loadBriefing()
            guard isCurrent(id, identity) else { return }
            briefing = value
            briefingFailed = false
        } catch {
            guard isCurrent(id, identity) else { return }
            briefingFailed = briefing == nil
        }
    }

    private func refreshHistory(id: UUID, identity: String?) async {
        do {
            let value = try await loadHistory()
            guard isCurrent(id, identity) else { return }
            history = value
            historyFailed = false
        } catch {
            guard isCurrent(id, identity) else { return }
            historyFailed = history == nil
        }
    }
}

struct EnergyView: View {
    @State private var insights = TodayInsightsController()
    @State private var data = EnergyDataController()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let appearance = DomainAppearance.energy

    @State private var showsServerScreen = false
    @State private var screen = DashboardScreenRequest.energy.model(days: EnergyDataController.historyDays)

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
        .accessibilityIdentifier("energy-scroll")
        .background { DomainBackdrop(appearance: appearance) }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .modifier(NativeScreenLifecycle(model: screen, showsServerScreen: showsServerScreen,
                                        active: scenePhase == .active, insights: insights,
                                        hasData: data.briefing != nil || data.history != nil) { loadImmediately in
            await ServerClient.shared.refreshServerLang()
            guard !Task.isCancelled else { return }
            await data.run(loadImmediately: loadImmediately)
        } refresh: { quiet in
            async let values: Void = refreshData(quiet: quiet)
            async let opinions: Void = insights.refresh()
            _ = await (values, opinions)
        })
    }

    private var page: some View {
        ServerScreenContainer(key: screen.key, params: screen.host.params, model: screen,
                              appearance: appearance, fallbackTitle: String(localized: "Energy"),
                              showsServerScreen: $showsServerScreen, insight: { slot in
            guard slot == "energy" else { return nil }
            return AnyView(DomainInsightSection(controller: insights, slot: slot, appearance: appearance)
                .insightLifecycle(insights))
        }) {
            legacyContent
        } empty: {
            energyUnavailable
        }
        .environment(\.domainTitleInBar, true)
        .foregroundStyle(Color.dsHorizonText)
    }

    private var legacyContent: some View {
        DashboardStack(spacing: .dsSpacingLg) {
            VStack(spacing: 16) {
                // Until today's bank exists the gauge shows the latest
                // energy the server has, and the header names its day.
                let latest = data.briefing?.standaloneEnergy
                DomainPageHeader(date: data.briefing?.displayedEnergyDate ?? data.briefing?.date)
                if let latest {
                    DomainGauge(value: latest.wholeNumber.formatted(), label: "Current energy",
                                fraction: latest.value / 100, appearance: appearance)
                        .accessibilityIdentifier("energy-current")
                } else {
                    DomainGauge(value: data.briefing?.displayedEnergyBank?.current.formatted() ?? "—", label: "Current energy",
                                fraction: data.briefing?.displayedEnergyBank.flatMap { Double($0.current) / 100 },
                                appearance: appearance)
                        .accessibilityIdentifier("energy-current")
                }
                if let key = data.briefing?.energyExplanationKey {
                    ExplanationWhyButton(key: key, date: data.briefing?.date, subject: String(localized: "Energy"))
                }
            }.domainHero(appearance)
            if let bank = data.briefing?.displayedEnergyBank {
                (dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: .dsSpacingSm)) : AnyLayout(HStackLayout(alignment: .top, spacing: .dsSpacingSm))) {
                    if let morning = bank.morningLevel {
                        DomainValueCard(title: "Morning level", value: morning.formatted(), icon: "battery.100percent", appearance: appearance)
                    }
                    DomainValueCard(title: "Drain so far", value: bank.drainSoFar.formatted(), icon: "arrow.down.right", appearance: appearance)
                }.fixedSize(horizontal: false, vertical: true).equalCardHeaders(!dynamicTypeSize.isAccessibilitySize)
                DomainInsightSection(controller: insights, slot: "energy", appearance: appearance).dashboardCard()
                if bank.verdictLabel != nil || !bank.verdictReason.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        if let label = bank.verdictLabel { Text(label).font(.dsBody.weight(.semibold)) }
                        if !bank.verdictReason.isEmpty { Text(bank.verdictReason).font(.dsBodySm).foregroundStyle(Color.dsHorizonTextSecondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16).domainSurface(appearance).dashboardCard()
                }
                (dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))) {
                    DomainValueCard(title: "Strain", value: bank.strain.formatted(), icon: "figure.run", appearance: appearance)
                    DomainValueCard(title: "Stress", value: bank.stress.formatted(), icon: "waveform.path.ecg", appearance: appearance)
                }.fixedSize(horizontal: false, vertical: true).equalCardHeaders(!dynamicTypeSize.isAccessibilitySize)
            } else if data.briefing?.standaloneEnergy != nil {
                // The gauge above already shows the latest value and its day.
                EmptyView()
            } else if data.briefingFailed || data.briefing != nil {
                energyUnavailable
            } else {
                ProgressView().accessibilityLabel("Loading").tint(appearance.accent).frame(maxWidth: .infinity)
            }
            historySection
            if data.briefing?.displayedEnergyBank == nil {
                DomainInsightSection(controller: insights, slot: "energy", appearance: appearance).dashboardCard()
            }
            if insights.unavailable, insights.response == nil {
                Text("Insights are unavailable. Pull to refresh.").foregroundStyle(Color.dsHorizonTextSecondary)
            }
            if let flags = data.briefing?.displayedEnergyBank?.flagDetails, !flags.isEmpty {
                VStack(alignment: .leading, spacing: .dsSpacing) {
                    ForEach(flags) { flag in
                        VStack(alignment: .leading, spacing: .dsSpacingXs) {
                            Text(flag.label).font(.dsBodySm.weight(.semibold))
                            Text(flag.description).font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.dsSpacing).domainSurface(appearance).dashboardCard()
            }
        }
    }

    private var energyUnavailable: some View {
        Text("Current energy is unavailable").foregroundStyle(Color.dsHorizonTextSecondary)
    }

    private func refreshData(quiet: Bool) async {
        await ServerClient.shared.refreshServerLang()
        guard !Task.isCancelled else { return }
        await data.refresh(quiet: quiet)
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            // The server echoes the day count it applied (#350); the
            // requested count labels the card until it does.
            Text("Energy history · \(data.history?.days ?? EnergyDataController.historyDays) days")
                .font(.system(.title3, design: .rounded).weight(.semibold))
            if let history = data.history {
                let points = history.points.sorted { $0.date < $1.date }
                if points.isEmpty {
                    Text("Energy history is not available yet").font(.dsBodySm)
                } else {
                    let plotted = points.compactMap { point in
                        MetricDateWindow.date(point.date).map { (id: point.date, date: $0, value: point.currentEOD) }
                    }
                    Chart(plotted, id: \.id) { point in
                        BarMark(x: .value("Date", point.date, unit: .day, calendar: MetricDateWindow.calendar),
                                y: .value("Energy", point.value), width: .ratio(0.8))
                            .foregroundStyle(appearance.accent)
                    }
                    .chartXAxis {
                        dashboardDateAxis(ticks: DashboardChartAxis.ticks(plotted.map(\.date),
                                                                          accessibilitySize: dynamicTypeSize.isAccessibilitySize,
                                                                          centered: true))
                    }
                    .chartYAxis {
                        AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                            AxisGridLine().foregroundStyle(Color.dsHorizonBorder)
                            AxisValueLabel().foregroundStyle(Color.dsHorizonTextSecondary)
                        }
                    }
                    .chartYScale(domain: Self.historyDomain(points))
                    .dynamicTypeSize(...DashboardChartAxis.labelSizeLimit)
                    .frame(height: 180)
                    .dashboardChartAccessibility(DashboardChartAccessibility(
                        title: String(localized: "Daily energy snapshots"),
                        series: [.init(name: String(localized: "Energy"),
                                       points: plotted.map { ($0.date, Double($0.value)) })],
                        isContinuous: false
                    ))
                    .accessibilityIdentifier("energy-history-chart")
                    DisclosureGroup {
                      ForEach(points.reversed()) { point in
                        HStack {
                            Text(displayDate(point.date))
                            Spacer()
                            Text(point.currentEOD.formatted()).monospacedDigit()
                        }
                        .font(.dsBodySm)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("energy-history-\(point.date)")
                      }
                    } label: {
                        Text("Daily energy snapshots")
                            .accessibilityIdentifier("energy-history-details")
                    }
                    .tint(Color.dsHorizonTextSecondary)
                }
            } else if data.historyFailed {
                Text("Energy history could not be loaded").font(.dsBodySm)
            } else {
                ProgressView().accessibilityLabel("Loading")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing).domainSurface(appearance)
    }

    /// Zero (or the lowest server value, if negative) up to the server's
    /// capacity, so the bars fill the card instead of a symmetric range.
    static func historyDomain(_ points: [EnergyHistoryPoint]) -> ClosedRange<Int> {
        let lower = min(0, points.map(\.currentEOD).min() ?? 0)
        let upper = max(points.map(\.capacity).max() ?? 0, points.map(\.currentEOD).max() ?? 0, lower + 1)
        return lower...upper
    }

    private func displayDate(_ raw: String) -> String {
        // The API returns calendar dates, not instants in the device zone.
        DisplayFormat.day(raw, style: .short)
    }
}
