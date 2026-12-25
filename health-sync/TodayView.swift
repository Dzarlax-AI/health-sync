import SwiftUI

struct TodayView: View {
    @Binding var selection: TabSelection
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("serverURL") private var serverURL = ""
    private let syncEngine = SyncEngine.shared
    @State private var screen = TodayScreenLayout.makeModel()
    @State private var gate = LegacyLoadGate.waiting
    @State private var core = TodayCoreController()
    @State private var isVisible = false
    @State private var aiBriefing = TodayAIBriefingController()
    @State private var todayInsights = TodayInsightsController(loader: {
        try await ServerClient.shared.todayInsights(includeToday: true)
    })
    @State private var screenExplanation: ScreenExplanationTarget?
    @State private var inboxController = TodayInboxController()
    @State private var showInbox = false
    @ViewerSetting private var viewerMode
    @State private var showSyncDetail = false
    @State private var deepLinkedInboxItemID: String?
    private let pushRouter = PushNavigationRouter.shared

    // Which stress-flag chip is currently expanded (tap-to-reveal-description).
    // nil = no description shown. Tapping the same chip again collapses it;
    // tapping another swaps. Lives on TodayView so expanded state survives
    // re-renders driven by AI-briefing polls.
    @State private var expandedStressFlag: String?

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var chosen: String?
    @State private var sessions = TodaySessions()
    @State private var push = TodayPush()

    private var choices: [TodayChoice] {
        if showingServer, let response = bundledScreen ?? screen.renderable?.0 {
            return TodayChoice.choices(in: response)
        }
        return briefing == nil || !nativeGate.isNative ? [] : TodayChoice.builtIn
    }

    private func summary(width contentWidth: CGFloat, wide: Bool, pane: TodayPane?) -> some View {
        NavigationStack {
            ZStack(alignment: .top) {
                DomainBackdrop(appearance: .recovery)
                ScrollView {
                    VStack(spacing: .dsSpacingLg) {
                        if !showingServer, let loadError, briefing != nil {
                            SyncRefreshBanner(message: loadError.message, detail: loadError.detail, lastLoadedAt: lastLoadedAt) {
                                Task { await load() }
                            }
                            .frame(width: contentWidth)
                        }
                        pageHeader(width: contentWidth)
                        if let bundledScreen {
                            if todayInsights.isStale {
                                SyncRefreshBanner(message: String(localized: "Showing previous data. Pull to refresh."), lastLoadedAt: nil) {
                                    Task { await todayInsights.refresh() }
                                }
                            }
                            ScreenContentView(response: bundledScreen, insight: insightSlot,
                                              onAction: { screenExplanation = ScreenExplanationTarget($0) },
                                              statusFirst: pane?.split == false && verdictSnapshot?.verdict?.state == "updating")
                        } else if bundledBriefing != nil {
                            content(width: contentWidth)
                        } else if let screen = layout.serverModel(screen) {
                            ServerScreenContainer(key: screen.key, model: screen, appearance: .recovery,
                                                  fallbackTitle: nil, insight: insightSlot) {
                                content(width: contentWidth)
                            } empty: {
                                emptyState(width: contentWidth)
                            }
                            .environment(\.previousNativeGate, gate)
                        } else {
                            content(width: contentWidth)
                        }
                    }
                    .frame(width: contentWidth, alignment: .leading)
                    .padding(.top, .dsSpacing)
                    .dsTabBarPadding()
                    .frame(maxWidth: .infinity)
                }
                .domainScrollViewport(.recovery)
                .accessibilityIdentifier("today-scroll")
            }
            .environment(\.todayPane, pane)
            .environment(\.dashboardTwoColumns, wide)
            .background {
                Color.clear.insightLifecycle(todayInsights)
                    .id(serverURL)
                    .id(syncEngine.lastSync)
            }
            .onDisappear { aiBriefing.cancelPolling() }
            .toolbar(.hidden, for: .navigationBar)
            .refreshable {
                async let inbox: Void = inboxController.refresh(clearResolved: true)
                async let detail: Void = sessions.refreshInline(pane?.split == false ? pane?.selected?.target : nil)
                await refreshToday()
                _ = await (inbox, detail)
            }
            .sheet(item: $screenExplanation) { ExplanationSheet(key: $0.key, date: $0.date) }
            .sheet(isPresented: $showSyncDetail) {
                SyncStatusDetailSheet(openSettings: { selection = .settings })
            }
            .navigationDestination(isPresented: $push.inSummary) { push.destination }
            .navigationDestination(isPresented: $showInbox) {
                InboxView(
                    unreadCount: inboxController.unreadCount,
                    onPromptAnswered: {
                        await refreshToday()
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
                        await refreshToday()
                        await inboxController.refresh(clearResolved: true)
                    },
                    onUnreadCountChanged: { count in
                        inboxController.updateUnreadCount(count)
                    }
                )
            }
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = DashboardLayout(viewport: proxy.size.width, typeSize: typeSize)
            let choice = TodayChoice.resolve(chosen, in: choices)
            let split = layout.splitToday && choice != nil
            let pane = TodayPane(split: split, selected: choice, choose: {
                chosen = $0
                push.destination = nil
            }, push: { push.destination = $0 }, sessions: sessions)
            HStack(spacing: 0) {
                summary(width: split ? layout.summaryWidth : layout.width,
                        wide: layout.twoColumns && !split, pane: layout.twoColumns ? pane : nil)
                    .frame(width: split ? layout.summaryWidth + 2 * .dsSpacing : nil)
                if split, let target = choice?.target {
                    NavigationStack {
                        sessions.detail(target, inline: false)
                            .environment(\.todayPane, pane)
                            .navigationDestination(isPresented: $push.inDetail) { push.destination }
                    }
                    .id(target)
                }
            }
            .frame(maxWidth: split ? layout.available + 2 * .dsSpacing : .infinity)
            .frame(maxWidth: .infinity)
            .onChange(of: split, initial: true) { _, split in push.split = split }
            .onChange(of: choice?.selectionID, initial: true) { _, id in
                if let id, layout.twoColumns { chosen = id }
            }
        }
        .environment(\.dashboardTabSelected, selection == .today)
        .onChange(of: pushRouter.pendingDestination) { _, _ in
            consumePushDestination()
        }
        .onChange(of: pushRouter.todayRequests) { _, _ in
            showInbox = false
            deepLinkedInboxItemID = nil
            push.destination = nil
            screenExplanation = nil
            showSyncDetail = false
        }
        .onChange(of: nativeGate, initial: true) { _, decision in gate = decision }
        .task(id: nativeGate.isNative) {
            guard nativeGate.isNative, !Task.isCancelled else { return }
            await core.loadOnAppear(capture: todayInsights.freshBriefing)
        }
        .onChange(of: todayInsights.response?.date) { _, date in
            if nativeGate.isNative, let date, let previous = core.briefing, previous.date != date, scenePhase == .active {
                Task { if nativeGate.isNative { await core.loadOnAppear(maxAge: 0, capture: todayInsights.freshBriefing) } }
            }
        }
        .task(id: nativeGate.isNative && todayInsights.unavailable && todayInsights.response == nil) {
            if nativeGate.isNative, todayInsights.unavailable, todayInsights.response == nil { await loadLegacyAI() }
        }
        .onChange(of: nativeGate.isNative) { _, native in
            if !native { aiBriefing.cancelPolling() }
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
        .onReceive(NotificationCenter.default.publisher(for: PushNotificationConstants.promptAnswered)) { _ in
            Task { await inboxController.refresh(clearResolved: true) }
        }
        .task {
            consumePushDestination()
            syncEngine.refreshConfiguration()
            await inboxController.refresh()
        }
        .onChange(of: serverURL) {
            // A new endpoint must not inherit the previous account's cached
            // dashboard while the first response for this endpoint loads.
            chosen = nil
            push.destination = nil
            sessions = TodaySessions()
            core.reset()
            aiBriefing.reset()
            todayInsights.reset()
            inboxController.reset()
            syncEngine.refreshConfiguration()
            screen = TodayScreenLayout.makeModel()
            gate = .waiting
            Task { await inboxController.refresh() }
        }
        .onChange(of: core.interrupted) {
            // A load cancelled before anything was shown (the view's task was
            // cancelled or replaced): load again instead of leaving Today empty.
            if core.interrupted, isVisible, !core.isLoading { Task { await load() } }
        }
        .onAppear { isVisible = true }
        .onDisappear {
            isVisible = false
            aiBriefing.cancelPolling()
        }
    }

    private var bundledBriefing: BriefingResponse? { todayInsights.response?.briefing }
    private var bundledScreen: ScreenResponse? { verdictSnapshot?.screen }
    private var briefing: BriefingResponse? {
        todayInsights.freshBriefing ?? core.briefing ?? bundledBriefing
    }
    private var history: [ReadinessPoint] { core.history }
    private var latestNight: SleepNight? { core.latestNight }
    private var isLoading: Bool { core.isLoading }
    private var loadError: DashboardError? { core.loadError }
    private var lastLoadedAt: Date? { core.lastLoadedAt }

    private var layout: TodayScreenLayout {
        TodayScreenLayout(usesVerdict: todayInsights.response?.usesVerdictLayout, unavailable: todayInsights.unavailable)
    }

    private var showingServer: Bool {
        bundledBriefing != nil ? bundledScreen != nil : layout == .verdict && screen.isShowingServerScreen
    }

    private var nativeGate: LegacyLoadGate {
        if bundledBriefing != nil { return bundledScreen == nil ? .initial : .server }
        return layout.nativeGate(previous: gate, model: screen)
    }

    private func insightSlot(_ slot: String) -> AnyView? {
        guard let snapshot = todayInsights.response else { return nil }
        let response = bundledScreen ?? screen.host.content
        let live = bundledScreen != nil || (screen.host.cachedSavedAt == nil && screen.host.renderable?.savedAt == nil)
        if slot == "day_summary" {
            guard live, response?.date == snapshot.date,
                  !todayInsights.isStale, let verdict = snapshot.verdict, let summary = snapshot.liveSummary else { return nil }
            return AnyView(TodayVerdictCard(verdict: verdict, evening: snapshot.evening, summary: summary, partialEvidence: snapshot.aiInsight?.partialEvidence == true))
        }
        guard slot == "today" else { return nil }
        if let response, (response.catalog ?? 1) >= 4, snapshot.verdict != nil {
            guard response.date == snapshot.date, live,
                  !todayInsights.isStale else { return nil }
            if let story = snapshot.currentDayStory {
                return AnyView(DayStoryView(partialEvidence: snapshot.aiInsight?.partialEvidence == true, text: story).id(story))
            }
            // The verdict already supplies the deterministic fallback when rendered.
            if response.renderableBlocks.contains(where: { $0.id == "today.verdict" }) { return nil }
        }
        return AnyView(InsightPairView(snapshot: snapshot, stale: todayInsights.isStale)
            .id("\(todayInsights.contentIdentity)-\(snapshot.date)-overall"))
    }

    private var showStandaloneInbox: Bool {
        briefing == nil && inboxController.supported && visibleSyncStatus != .notConfigured && SyncUIFixtures.state == nil
    }

    @ViewBuilder
    private func pageHeader(width: CGFloat) -> some View {
        if briefing != nil || showStandaloneInbox || todayInsights.response != nil ||
            (!isLoading && visibleSyncStatus != .notConfigured && SyncUIFixtures.state != nil) {
            let date = TodayScreenLayout.headerDate(showingServer: showingServer, screen: bundledScreen?.date ?? screen.renderable?.0.date,
                                                    briefing: briefing?.date, insights: todayInsights.response?.date)
            TodayPageHeader(
                date: date ?? "",
                sync: SyncStatusSummary(state: visibleSyncState),
                openSyncStatus: openSyncStatus,
                showInbox: showStandaloneInbox || (briefing != nil && inboxController.supported),
                inboxUnreadCount: inboxController.unreadCount,
                openInbox: { showInbox = true }
            )
            .frame(width: width, alignment: .leading)
        }
    }

    @ViewBuilder
    private func content(width: CGFloat) -> some View {
        if showStandaloneInbox || briefing != nil { pendingCheckinSection(width: width) }
        if let briefing {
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
                TodayVerdictCard(verdict: verdict, evening: snapshot.evening, summary: todayInsights.isStale ? nil : snapshot.liveSummary, partialEvidence: snapshot.aiInsight?.partialEvidence == true, stale: todayInsights.isStale)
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
            if let loadError {
                DashboardErrorBlock(error: loadError, minHeight: 160) { Task { await load() } }
                    .frame(width: width)
                    .horizonSurface()
            } else if isLoading {
                DashboardLoadingBlock(minHeight: 160)
                    .frame(width: width)
            }
            if let verdict = snapshot.verdict {
                TodayVerdictCard(verdict: verdict, evening: snapshot.evening, summary: todayInsights.isStale ? nil : snapshot.liveSummary, partialEvidence: snapshot.aiInsight?.partialEvidence == true, stale: todayInsights.isStale)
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
            EmptyView() // The native header provides the fixture status entry point.
        } else if let loadError {
            DashboardErrorBlock(error: loadError) { Task { await load() } }
                .frame(width: width)
        } else if core.hasAnswer {
            emptyState(width: width)
        } else {
            // No answer yet (or the last load was cancelled): never claim
            // there is no data before the server has said so.
            TodayLoadingState()
                .frame(width: width)
        }
    }

    private func emptyState(width: CGFloat) -> some View {
        DashboardEmptyBlock(message: "No data yet. Pull to refresh.").frame(width: width)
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
        if !todayInsights.isStale, snapshot.liveSummary == nil, let story = snapshot.currentDayStory {
            DayStoryView(partialEvidence: snapshot.aiInsight?.partialEvidence == true, text: story).id(story)
        }
        TodayFindingsBlock(findings: snapshot.findings, lines: snapshot.lines,
                           date: snapshot.date, selection: $selection)
            .frame(width: width)
        TodayMonitorBlock(tiles: snapshot.monitor, date: snapshot.date, selection: $selection)
            .frame(width: width)
    }

    @ViewBuilder
    private func pendingCheckinSection(width: CGFloat) -> some View {
        if inboxController.supported && !viewerMode &&
            (inboxController.activePrompt != nil || inboxController.submissionState != .idle) {
            TodayPendingCheckinCard(
                controller: inboxController,
                onAnswered: {
                    await refreshToday()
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

    // Pull-to-refresh and every check-in entry point need a new capture
    // before the native fallback can consume the updated briefing.
    private func refreshToday() async {
        await layout.refresh(screen, bundled: bundledBriefing != nil, gate: { nativeGate },
                             insights: { await todayInsights.refresh() }, native: { await load() })
    }

    private func load() async {
        guard nativeGate.isNative else { return }
        await core.load(capture: todayInsights.freshBriefing)
    }

    private func loadLegacyAI() async {
        if let ai = try? await ServerClient.shared.aiBriefing(),
           !Task.isCancelled, nativeGate.isNative, todayInsights.response == nil {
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
