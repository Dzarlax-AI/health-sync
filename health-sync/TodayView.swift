import SwiftUI

struct TodayView: View {
    @Binding var selection: TabSelection
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("serverURL") private var serverURL = ""
    private let syncEngine = SyncEngine.shared
    @State private var briefing: BriefingResponse?
    @State private var history: [ReadinessPoint] = []
    @State private var latestNight: SleepNight?
    @State private var isLoading = false
    @State private var loadError: DashboardError?
    @State private var lastLoadedAt: Date?
    @State private var loadGeneration = UUID()
    @State private var aiBriefing = TodayAIBriefingController()
    @State private var todayInsights = TodayInsightsController()
    @State private var inboxController = TodayInboxController()
    @State private var showInbox = false
    @State private var showSyncDetail = false
    @State private var deepLinkedInboxItemID: String?
    private let pushRouter = PushNavigationRouter.shared

    // Which stress-flag chip is currently expanded (tap-to-reveal-description).
    // nil = no description shown. Tapping the same chip again collapses it;
    // tapping another swaps. Lives on TodayView so expanded state survives
    // re-renders driven by AI-briefing polls.
    @State private var expandedStressFlag: String?

    var body: some View {
        NavigationStack {
            GeometryReader { viewport in
                let contentWidth = max(0, viewport.size.width - (2 * .dsSpacing))
                ZStack(alignment: .top) {
                    DomainBackdrop(appearance: .recovery)

                    ScrollView {
                        VStack(spacing: .dsSpacingLg) {
                            if let loadError, briefing != nil {
                                SyncRefreshBanner(message: loadError.message, detail: loadError.detail, lastLoadedAt: lastLoadedAt) {
                                    Task { await load() }
                                }
                                .frame(width: contentWidth)
                            }
                            content(width: contentWidth)
                        }
                        .frame(width: contentWidth, alignment: .leading)
                        .padding(.top, .dsSpacingXl)
                        .padding(.bottom, .dsTabBarClearance)
                        .frame(maxWidth: .infinity)
                    }
                    .domainScrollViewport(.recovery)
                    .accessibilityIdentifier("today-scroll")
                }
            }
            .insightLifecycle(todayInsights)
            .onDisappear { aiBriefing.cancelPolling() }
            .toolbar(.hidden, for: .navigationBar)
            .refreshable {
                async let core: Void = load()
                async let insights: Void = todayInsights.refresh()
                async let inbox: Void = inboxController.refresh(clearResolved: true)
                _ = await (core, insights, inbox)
            }
            .sheet(isPresented: $showSyncDetail) {
                SyncStatusDetailSheet(openSettings: { selection = .settings })
            }
            .navigationDestination(isPresented: $showInbox) {
                InboxView(
                    onPromptAnswered: {
                        await load()
                        await inboxController.refresh()
                    },
                    onUnreadCountChanged: { count in
                        inboxController.updateUnreadCount(count)
                    }
                )
            }
            .navigationDestination(item: $deepLinkedInboxItemID) { itemID in
                InboxDetailView(
                    itemID: itemID,
                    onPromptAnswered: {
                        await load()
                        await inboxController.refresh(clearResolved: true)
                    },
                    onUnreadCountChanged: { count in
                        inboxController.updateUnreadCount(count)
                    }
                )
            }
        }
        .onChange(of: pushRouter.pendingDestination) { _, _ in
            consumePushDestination()
        }
        .task(id: todayInsights.response?.date) {
            if let date = todayInsights.response?.date, let briefing, briefing.date != date,
               scenePhase == .active { await load() }
        }
        .task(id: todayInsights.unavailable) {
            if todayInsights.unavailable, todayInsights.response == nil { await loadLegacyAI() }
        }
        .onChange(of: todayInsights.response?.snapshotVersion) {
            if todayInsights.response != nil { aiBriefing.reset() }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                Task { await inboxController.refresh(clearResolved: true) }
            } else {
                aiBriefing.cancelPolling()
            }
        }
        .task {
            consumePushDestination()
            syncEngine.refreshConfiguration()
            async let core: Void = load()
            async let inbox: Void = inboxController.refresh()
            _ = await (core, inbox)
        }
        .onChange(of: serverURL) {
            // A new endpoint must not inherit the previous account's cached
            // dashboard while the first response for this endpoint loads.
            briefing = nil
            history = []
            latestNight = nil
            aiBriefing.reset()
            todayInsights.reset()
            inboxController.reset()
            loadError = nil
            lastLoadedAt = nil
            syncEngine.refreshConfiguration()
            Task {
                async let core: Void = load()
                async let inbox: Void = inboxController.refresh()
                _ = await (core, inbox)
            }
        }
        .onDisappear {
            aiBriefing.cancelPolling()
            todayInsights.invalidateRequest()
        }
    }

    @ViewBuilder
    private func content(width: CGFloat) -> some View {
        let showStandaloneInbox = briefing == nil &&
            inboxController.supported &&
            visibleSyncStatus != .notConfigured &&
            SyncUIFixtures.state == nil

        if showStandaloneInbox {
            TodayPageHeader(
                date: todayInsights.response?.date ?? "",
                sync: SyncStatusSummary(state: visibleSyncState),
                openSyncStatus: openSyncStatus,
                showInbox: true,
                inboxUnreadCount: inboxController.unreadCount,
                openInbox: { showInbox = true }
            )
            .frame(width: width, alignment: .leading)
            pendingCheckinSection(width: width)
        }

        if let briefing {
            TodayPageHeader(
                date: briefing.date,
                sync: SyncStatusSummary(state: visibleSyncState),
                openSyncStatus: openSyncStatus,
                showInbox: inboxController.supported,
                inboxUnreadCount: inboxController.unreadCount,
                openInbox: { showInbox = true }
            )
                .frame(width: width, alignment: .leading)
            pendingCheckinSection(width: width)
            if let snapshot = verdictSnapshot, let verdict = snapshot.verdict {
                TodayHeroBlock(
                    briefing: briefing,
                    history: history,
                    expandedStressFlag: $expandedStressFlag,
                    contentWidth: width,
                    selection: $selection,
                    aiResponse: nil,
                    aiGenerating: false,
                    todayInsights: nil,
                    showsNarrative: false,
                    latestNight: latestNight
                )
                TodayVerdictCard(verdict: verdict, evening: snapshot.evening, stale: todayInsights.isStale)
                    .frame(width: width)
                verdictSections(snapshot: snapshot, width: width)
                if let alerts = briefing.alerts, !alerts.isEmpty {
                    TodayAlertsBlock(alerts: alerts)
                        .frame(width: width)
                }
            } else {
                TodayHeroBlock(
                    briefing: briefing,
                    history: history,
                    expandedStressFlag: $expandedStressFlag,
                    contentWidth: width,
                    selection: $selection,
                    aiResponse: aiBriefing.response,
                    aiGenerating: aiBriefing.generating,
                    todayInsights: todayInsights.response,
                    insightsStale: todayInsights.isStale,
                    insightsIdentity: todayInsights.contentIdentity,
                    latestNight: latestNight
                )
                if let alerts = briefing.alerts, !alerts.isEmpty {
                    TodayAlertsBlock(alerts: alerts)
                        .frame(width: width)
                }
                if let todaySnapshot = todayInsights.response, !todaySnapshot.domains.isEmpty {
                    TodayInsightsDomainsBlock(snapshot: todaySnapshot, selection: $selection, today: briefing.effectiveToday)
                        .frame(width: width)
                }
                if todayInsights.response == nil, briefing.dailyDecision == nil, !aiBriefing.disabled {
                    TodayAIInsightBlock(
                        response: aiBriefing.response,
                        generating: aiBriefing.generating
                    )
                    .frame(width: width)
                }
                if todayInsights.response?.domains.isEmpty != false,
                   let sections = briefing.sections, !sections.isEmpty {
                    TodayOverviewBlock(sections: sections, selection: $selection)
                        .frame(width: width)
                }
            }
        } else if let snapshot = todayInsights.response {
            // The briefing (rings, readiness) is missing while the insights
            // loaded: keep the header and put the briefing's state where the
            // rings would be, so a failure is never silent.
            if !showStandaloneInbox {
                TodayPageHeader(
                    date: snapshot.date,
                    sync: SyncStatusSummary(state: visibleSyncState),
                    openSyncStatus: openSyncStatus
                )
                .frame(width: width, alignment: .leading)
            }
            if let loadError {
                DashboardErrorBlock(error: loadError, minHeight: 160) { Task { await load() } }
                    .frame(width: width)
                    .horizonSurface()
            } else if isLoading {
                DashboardLoadingBlock(minHeight: 160)
                    .frame(width: width)
            }
            if let verdict = snapshot.verdict {
                TodayVerdictCard(verdict: verdict, evening: snapshot.evening, stale: todayInsights.isStale)
                    .frame(width: width)
            }
            if snapshot.usesVerdictLayout {
                verdictSections(snapshot: snapshot, width: width)
            } else {
                InsightPairView(snapshot: snapshot, stale: todayInsights.isStale)
                    .id("\(todayInsights.contentIdentity)-\(snapshot.date)-overall")
                TodayInsightsDomainsBlock(snapshot: snapshot, selection: $selection)
            }
        } else if isLoading {
            TodayLoadingState()
                .frame(width: width)
        } else if visibleSyncStatus == .notConfigured ||
                    (loadError?.kind == .missingConfig && SyncUIFixtures.state == nil) {
            DashboardNotConfiguredBlock(connectIdentifier: "today-connect-server")
                .frame(width: width)
        } else if SyncUIFixtures.state != nil {
            // Dashboard requests are deliberately disabled in UI tests so a
            // fixture never reads real credentials or reaches the network.
            // Still render the status entry point: these tests exercise the
            // sync state, not the dashboard data source.
            TodayPageHeader(
                date: "",
                sync: SyncStatusSummary(state: visibleSyncState),
                openSyncStatus: openSyncStatus
            )
            .frame(width: width, alignment: .leading)
        } else if let loadError {
            DashboardErrorBlock(error: loadError) { Task { await load() } }
                .frame(width: width)
        } else {
            DashboardEmptyBlock(message: "No data yet. Pull to refresh.")
                .frame(width: width)
        }
    }

    /// The insights snapshot when it carries a verdict (Today v2). Without
    /// one — an older server, a failed revision or no snapshot at all —
    /// Today keeps the previous layout.
    private var verdictSnapshot: TodayInsightsResponse? {
        guard let snapshot = todayInsights.response, snapshot.usesVerdictLayout else { return nil }
        return snapshot
    }

    /// Below the verdict: "What to look at" (only when there is something
    /// to say), then the always-visible health monitor.
    @ViewBuilder
    private func verdictSections(snapshot: TodayInsightsResponse, width: CGFloat) -> some View {
        TodayFindingsBlock(findings: snapshot.findings, lines: snapshot.lines,
                           date: snapshot.date, selection: $selection)
            .frame(width: width)
        TodayMonitorBlock(tiles: snapshot.monitor, date: snapshot.date, selection: $selection)
            .frame(width: width)
    }

    @ViewBuilder
    private func pendingCheckinSection(width: CGFloat) -> some View {
        if inboxController.supported &&
            (inboxController.activePrompt != nil || inboxController.submissionState != .idle) {
            TodayPendingCheckinCard(
                controller: inboxController,
                onAnswered: {
                    await load()
                    await inboxController.refresh()
                }
            )
            .frame(width: width)
        }
    }

    private func consumePushDestination() {
        guard let destination = pushRouter.consume() else { return }
        showInbox = false
        deepLinkedInboxItemID = destination.itemID
        Task { await inboxController.refresh(clearResolved: true) }
    }

    private func load() async {
        let requestGeneration = UUID()
        loadGeneration = requestGeneration
        isLoading = true
        // Only the newest generation owns the spinner, including on early return.
        defer { if requestGeneration == loadGeneration { isLoading = false } }
        loadError = nil
        async let briefingTask = ServerClient.shared.healthBriefing()
        async let historyTask = ServerClient.shared.readinessHistory(days: 30)
        async let nightTask = ServerClient.shared.latestSleepNight()

        do {
            let briefing = try await briefingTask
            guard !Task.isCancelled, requestGeneration == loadGeneration else { return }
            self.briefing = briefing
            let loadedHistory = (try? await historyTask) ?? []
            guard !Task.isCancelled, requestGeneration == loadGeneration else { return }
            self.history = loadedHistory
            // A failed lookup keeps the night already on screen; only a
            // successful answer (a night or none) replaces it.
            if let night = try? await nightTask {
                guard !Task.isCancelled, requestGeneration == loadGeneration else { return }
                self.latestNight = night
            }
            self.lastLoadedAt = Date()
        } catch {
            guard !Task.isCancelled, requestGeneration == loadGeneration,
                  let mapped = DashboardError.make(error) else { return }
            self.loadError = mapped
        }
    }

    private func loadLegacyAI() async {
        if let ai = try? await ServerClient.shared.aiBriefing(),
           !Task.isCancelled, todayInsights.response == nil {
            aiBriefing.apply(ai)
            aiBriefing.schedulePollingIfNeeded(for: briefing?.dailyDecision?.id)
        }
    }

    private var visibleSyncState: SyncUIState {
        SyncUIFixtures.state ?? syncEngine.uiState
    }

    private var visibleSyncStatus: SyncStatus { visibleSyncState.status }

    /// Connecting a server needs the Settings form; every other state opens
    /// the small detail sheet instead of leaving Today.
    private func openSyncStatus() {
        if visibleSyncStatus == .notConfigured {
            selection = .settings
        } else {
            showSyncDetail = true
        }
    }
}

#Preview {
    TodayView(selection: .constant(.today))
}

private struct TodayLoadingState: View {
    var body: some View {
        VStack(spacing: .dsSpacingLg) {
            VStack(alignment: .leading, spacing: .dsSpacing) {
                skeletonLine(width: 118, height: 14)
                skeletonLine(width: 190, height: 34)
                skeletonLine(width: nil, height: 12)
                skeletonLine(width: 240, height: 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.dsSpacing)
            .horizonSurface()

            HStack(spacing: .dsSpacingSm) {
                skeletonCard()
                skeletonCard()
            }

            VStack(spacing: .dsSpacingSm) {
                skeletonLine(width: nil, height: 12)
                skeletonLine(width: nil, height: 12)
                skeletonLine(width: 220, height: 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.dsSpacing)
            .horizonSurface()
        }
        .redacted(reason: .placeholder)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading your health data")
    }

    private func skeletonCard() -> some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            skeletonLine(width: 72, height: 12)
            skeletonLine(width: 94, height: 22)
            skeletonLine(width: 116, height: 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing)
        .horizonSurface()
    }

    private func skeletonLine(width: CGFloat?, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Color.dsHorizonSurfaceTint)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }
}
