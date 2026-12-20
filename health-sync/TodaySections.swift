import SwiftUI
import Charts

struct TodayPageHeader: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let date: String
    let sync: SyncStatusSummary
    let openSyncStatus: () -> Void
    var showInbox: Bool = false
    var inboxUnreadCount: Int = 0
    var openInbox: (() -> Void)? = nil

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                titleBlock
                actions()
            }
        } else {
            // The buttons sit to the right of the title. The large title is
            // never squeezed or hyphenated: when the status text does not fit
            // beside it, a calm status shrinks to its symbol, while one that
            // needs attention keeps its text and moves under the date.
            ViewThatFits(in: .horizontal) {
                titleRow(actions())
                if sync.isCalm { titleRow(actions(compact: true)) }
                VStack(alignment: .leading, spacing: 8) {
                    titleBlock
                    actions()
                }
            }
        }
    }

    private func titleRow(_ actions: some View) -> some View {
        // Centered on the title and date together, not on the title alone.
        HStack(alignment: .center, spacing: 12) {
            titleBlock.fixedSize()
            Spacer(minLength: 0)
            actions
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Today")
                .font(.dsTitle.weight(.semibold))
                .foregroundStyle(Color.dsHorizonText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(verbatim: formattedDate)
                .font(.dsBodySm)
                .foregroundStyle(Color.dsHorizonTextSecondary)
        }
    }

    private func actions(compact: Bool = false) -> some View {
        HStack(spacing: 8) {
            if showInbox, let openInbox {
                Button(action: openInbox) {
                    Image(systemName: "tray.full")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.dsHorizonText)
                        .frame(width: 34, height: 34)
                        .background(Color.dsHorizonSurfaceTint, in: Circle())
                        .overlay(alignment: .topTrailing) {
                            if inboxUnreadCount > 0 {
                                Text(verbatim: inboxUnreadCount > 99 ? "99+" : "\(inboxUnreadCount)")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(Color.dsAccentForeground)
                                    .padding(.horizontal, 4)
                                    .frame(minWidth: 16, minHeight: 16)
                                    .background(Color.dsAccent, in: Capsule())
                                    .offset(x: 4, y: -4)
                            }
                        }
                }
                .buttonStyle(.plain)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityLabel(
                    inboxUnreadCount > 0
                        ? Text("Inbox, \(inboxUnreadCount) unread")
                        : Text("Inbox")
                )
                .accessibilityIdentifier("today-open-inbox")
            }
            TodayHeaderSyncButton(summary: sync, iconOnly: compact, action: openSyncStatus)
        }
        // The status line must stay readable; the date wraps instead.
        .layoutPriority(1)
    }

    private var formattedDate: String {
        DisplayFormat.day(date, style: .header)
    }
}

struct TodayHeroBlock: View {
    @Environment(\.todayPane) private var pane
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let briefing: BriefingResponse
    let history: [ReadinessPoint]
    @Binding var expandedStressFlag: String?
    let contentWidth: CGFloat
    @Binding var selection: TabSelection
    let aiResponse: AIBriefingResponse?
    let aiGenerating: Bool
    let todayInsights: TodayInsightsResponse?
    var insightsStale = false
    var insightsIdentity: UUID?
    /// Today v2 puts the verdict under the rings and drops the narrative
    /// cards; the legacy layout keeps both.
    var showsNarrative = true
    /// The newest night on the server (`/api/sleep/nights?latest=1`), the
    /// same row the sleep tab shows.
    var latestNight: SleepNight?

    var body: some View {
        VStack(spacing: 16) {
            let layout = pane?.split == true || dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 20)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
            layout {
                // One rule with the sleep ring: until today's bank exists
                // the ring shows the latest energy the server has, dated.
                let bank = briefing.displayedEnergyBank
                let latest = briefing.standaloneEnergy
                let older = LatestDating.shortDate(briefing.displayedEnergyDate, today: briefing.effectiveToday)
                let energyTitle: LocalizedStringKey = older.map { "Energy of \($0)" } ?? "Energy now"
                ring(.energy(), id: "energy") {
                    if let latest {
                        gauge(value: latest.wholeNumber.formatted(), score: latest.wholeNumber, label: "of 100",
                              title: energyTitle, fraction: latest.value / 100, appearance: .energy)
                    } else {
                        gauge(value: bank?.current.formatted() ?? "—", score: bank?.current,
                              label: bank == nil ? "Current energy" : "of 100",
                              title: energyTitle, fraction: bank.map { Double($0.current) / 100 }, appearance: .energy)
                    }
                } caption: {
                    if older != nil {
                        // A dated older value gets no "Why?": the explanation is for today's number.
                        caption(title: energyTitle, appearance: .energy, key: nil)
                    } else {
                        caption(title: "Energy now", appearance: .energy, key: briefing.energyExplanationKey)
                    }
                    if older == nil, let morning = bank?.morningLevel {
                        Text("Morning: \(morning)")
                            .font(.caption2).foregroundStyle(Color.dsHorizonTextSecondary)
                            .accessibilityIdentifier("today-energy-morning")
                    }
                }
                let recovery = briefing.displayedRecovery
                let recoveryDate = recovery.flatMap { LatestDating.shortDate($0.date, today: briefing.effectiveToday) }
                let recoveryTitle: LocalizedStringKey = recoveryDate.map { "Recovery of \($0)" } ?? "Recovery this morning"
                ring(.section("recovery"), id: "recovery") {
                    gauge(value: recovery.map { "\($0.wholeNumber)" } ?? "—", score: recovery?.wholeNumber,
                          label: "of 100", title: recoveryTitle,
                          fraction: recovery.map { $0.value / 100 }, appearance: .recovery)
                } caption: {
                    if recoveryDate != nil {
                        caption(title: recoveryTitle, appearance: .recovery, key: nil)
                    } else {
                        caption(title: "Recovery this morning", appearance: .recovery,
                                key: ExplanationKey.normalized(briefing.readinessExplanationKey))
                    }
                }
                // One rule with the sleep tab: until today's night arrives
                // the ring shows the latest night the server has, dated.
                let score = briefing.sleepQuality?.scorePct
                let night = score == nil ? latestNight : nil
                let nightDate = night.flatMap { LatestDating.shortDate($0.date, today: briefing.effectiveToday) }
                let nightTitle: LocalizedStringKey = nightDate.map { "Sleep of \($0)" } ?? "Sleep last night"
                ring(.sleep, id: "sleep") {
                    if let score {
                        gauge(value: "\(score)", score: score, label: "of 100", title: "Sleep last night",
                              fraction: Double(score) / 100, appearance: .sleep)
                    } else if let night {
                        // A night without sleep time still names its day.
                        gauge(value: SleepPresentation.hours(night.asleepHours), score: nil,
                              label: "Sleep time", title: nightTitle,
                              fraction: nil, appearance: .sleep)
                    } else {
                        // No night on the server at all: a dash, not "0%".
                        gauge(value: "—", score: nil, label: "of 100", title: "Sleep last night",
                              fraction: nil, appearance: .sleep)
                    }
                } caption: {
                    if nightDate != nil {
                        caption(title: nightTitle, appearance: .sleep, key: nil)
                    } else {
                        caption(title: "Sleep last night", appearance: .sleep,
                                key: score != nil ? briefing.sleepScoreExplanationKey : nil,
                                subject: String(localized: "Sleep score"))
                    }
                }
            }
            .buttonStyle(.plain)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)

            pane?.inlineDetail
            if !showsNarrative {
                EmptyView()
            } else if let todayInsights {
                InsightPairView(snapshot: todayInsights, stale: insightsStale)
                    .id("\(insightsIdentity?.uuidString ?? "")-\(todayInsights.date)-overall")
                    .frame(width: contentWidth)
            } else if briefing.dailyDecision != nil {
                TodayDailyPlanCard(
                    decision: briefing.dailyDecision!,
                    headline: briefing.headline,
                    aiResponse: aiResponse,
                    aiGenerating: aiGenerating
                )
                .frame(width: contentWidth)
            } else if shouldShowNarrativeCard {
                TodayHeroNarrativeCard(
                    briefing: briefing,
                    history: history,
                    expandedStressFlag: $expandedStressFlag,
                    showsDetails: shouldShowHeroDetails
                )
                .frame(width: contentWidth)
            }
        }
        .frame(width: contentWidth, alignment: .leading)
    }

    @ViewBuilder
    private func ring<Gauge: View, Caption: View>(_ target: TodayTarget, id: String,
                                                 @ViewBuilder gauge: @escaping () -> Gauge,
                                                 @ViewBuilder caption: @escaping () -> Caption) -> some View {
        if let pane {
            TodayRingCard(pane: pane, choiceID: id, identifier: "today-ring-\(id)") {
                gauge().frame(width: 76)
            } caption: { caption() }
        } else {
            VStack(spacing: 2) {
                Group {
                    switch target {
                    case .energy: NavigationLink { EnergyView() } label: { gauge() }
                    case .section(let key, _): NavigationLink { SectionDetailView(sectionKey: key) } label: { gauge() }
                    case .sleep: Button { selection = .sleep } label: { gauge() }
                    }
                }.accessibilityIdentifier("today-ring-\(id)")
                caption()
            }
        }
    }

    /// The ring itself: value and "of 100" (or the energy/efficiency label).
    private func gauge(value: String, score: Int?, label: LocalizedStringKey, title: LocalizedStringKey,
                       fraction: Double?, appearance: DomainAppearance) -> some View {
        let efficiencyFallback = appearance == .sleep && score == nil
        return VStack(spacing: 10) {
            DomainGauge(value: value, label: dynamicTypeSize.isAccessibilitySize ? title : label,
                        fraction: fraction, appearance: appearance, size: pane == nil ? DashboardLayout.ringSize(width: contentWidth) : 76,
                        compact: true, showsCaption: !efficiencyFallback)
            if dynamicTypeSize.isAccessibilitySize, !efficiencyFallback {
                Text(label).font(.caption).foregroundStyle(Color.dsHorizonTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(score.map { Text(String(localized: "\($0) of 100")) } ?? Text(value))
    }

    /// Caption under a ring with an inline, quiet "?" at the end of its text
    /// when the server announces an explanation for exactly the number the
    /// ring shows. The "?" wraps with the words, so a two-line caption keeps
    /// it at the end of the last line and the three captions stay top-aligned.
    private func caption(title: LocalizedStringKey, appearance: DomainAppearance, key: String?,
                         subject: String? = nil) -> some View {
        let whySubject = subject ?? (appearance == .energy ? String(localized: "Energy") : String(localized: "Recovery"))
        return TodayRingCaption(title: title, appearance: appearance, key: key, date: briefing.date,
                                subject: whySubject)
    }

    private var shouldShowHeroDetails: Bool {
        if let headline = briefing.headline, !headline.detail.isEmpty { return true }
        if briefing.displayedEnergyBank != nil { return true }
        return !history.isEmpty
    }

    private var shouldShowNarrativeCard: Bool {
        briefing.headline?.title.isEmpty == false
            || briefing.readinessTip?.isEmpty == false
            || shouldShowHeroDetails
    }
}

private struct TodayRingCaption: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Beside the ring in a card, the caption starts at the ring; under it, it is centred.
    @Environment(\.todayPane) private var pane
    let title: LocalizedStringKey
    let appearance: DomainAppearance
    let key: String?
    let date: String
    let subject: String
    @State private var showsExplanation = false

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // The gauge already reads the title; only the "Why?" stays.
                if let key {
                    ExplanationWhyButton(key: key, date: date, subject: subject, compact: true)
                }
            } else if let key {
                Button { showsExplanation = true } label: {
                    // A no-break space keeps the "?" glued to the last word.
                    Text("\(Text(title).foregroundStyle(Color.dsHorizonText))\u{00A0}\(Text(Image(systemName: "questionmark.circle")).foregroundStyle(Color.dsHorizonTextSecondary))")
                        .font(.system(.caption).weight(.semibold))
                        .multilineTextAlignment(pane == nil ? .center : .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(String(localized: "Why?")) \(subject)")
                .accessibilityIdentifier("explanation-why-\(key)")
                .sheet(isPresented: $showsExplanation) { ExplanationSheet(key: key, date: date) }
            } else {
                Text(title)
                    .font(.system(.caption).weight(.semibold)).foregroundStyle(Color.dsHorizonText)
                    .multilineTextAlignment(pane == nil ? .center : .leading).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("today-ring-caption-\(appearance)")
            }
        }
        .frame(maxWidth: .infinity, alignment: dynamicTypeSize.isAccessibilitySize ? .trailing : pane == nil ? .center : .leading)
    }
}

struct TodayInsightsDomainsBlock: View {
    let snapshot: TodayInsightsResponse
    @Binding var selection: TabSelection
    /// The briefing's "today"; the snapshot's own day when the caller has none.
    var today: String?

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            Text("Today by domain").font(.system(.title3, design: .rounded).weight(.semibold))
            DashboardStack(alignment: .center, spacing: .dsSpacingSm) {
                ForEach(snapshot.domains) { domain in
                    TodayInsightDomainLink(domain: domain, selection: $selection, today: today ?? snapshot.date)
                        .dashboardCard()
                }
            }
            if !snapshot.changes.isEmpty {
                VStack(alignment: .leading, spacing: .dsSpacingSm) {
                    Text("Changes today").font(.system(.headline, design: .rounded))
                    ForEach(snapshot.changes) { change in
                        Text(change.title).font(.dsBodySm.weight(.semibold))
                        Text(change.detail).font(.dsBodySm).foregroundStyle(Color.dsHorizonTextSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.dsSpacing).dsCard()
                .accessibilityIdentifier("insight-changes")
            }
        }
    }
}

private struct TodayInsightDomainLink: View {
    let domain: TodayInsightDomain
    @Binding var selection: TabSelection
    let today: String

    private var destination: InsightDestination { .resolve(domain: domain) }
    private var isNavigable: Bool { destination != .none }

    @ViewBuilder
    var body: some View {
        Group {
            switch destination {
            case .sleep:
                Button { selection = .sleep } label: { card }.buttonStyle(.plain)
            case .energy:
                TodayLink { EnergyView() } label: { card }.buttonStyle(.plain)
            case .section(let key):
                TodayLink { SectionDetailView(sectionKey: key) } label: { card }.buttonStyle(.plain)
            case .none: card
            }
        }
        .accessibilityIdentifier("insight-domain-\(domain.key)")
    }

    private var dataStateLabel: String {
        switch domain.dataState {
        case "fresh": return String(localized: "Data is current")
        case "partial": return String(localized: "Partial data")
        case "stale": return String(localized: "Data needs updating")
        default: return String(localized: "Not enough data")
        }
    }

    /// Stale or partial data names the day it is from; current data does not.
    private var dataStateText: String {
        TodayDomainPresentation.dataStateText(dataStateLabel, state: domain.dataState, asOf: domain.asOf, today: today)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: .dsSpacingXs) {
            HStack(alignment: .firstTextBaseline, spacing: .dsSpacingSm) {
                Text(domain.summary)
                    .font(.system(.headline, design: .rounded))
                    .foregroundStyle(Color.dsHorizonText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: isNavigable ? "chevron.right" : "circle.fill")
                    .font(isNavigable ? .dsCaption.weight(.semibold) : .system(.caption2).weight(.semibold))
                    .imageScale(isNavigable ? .medium : .small)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .accessibilityHidden(true)
            }
            Text(verbatim: dataStateText).font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)

        }
        .padding(.dsSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonSurface()
        .accessibilityElement(children: .combine)
    }
}

extension SyncStatusSummary {
    /// Nothing for the user to do: the symbol alone is enough in a tight row.
    var isCalm: Bool {
        if viewerOnly { return true }
        switch status {
        case .accepted, .noData, .sending: return true
        default: return false
        }
    }
}

private struct TodayHeaderSyncButton: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let summary: SyncStatusSummary
    var iconOnly = false
    let action: () -> Void

    private var status: SyncStatus { summary.status }

    var body: some View {
        // The retry countdown ("Retry in 10 min") must stay current while
        // Today is open; the label itself stays one short line.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let label = summary.pillText(now: context.date)
            Button(action: action) {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.dsCaption.weight(.bold))
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                    if !iconOnly {
                        Text(verbatim: label)
                            .font(.dsCaption.weight(.semibold))
                            // One line normally; at accessibility sizes the
                            // header stacks and the line may wrap, never truncate.
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                            .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
                    }
                }
                .foregroundStyle(Color.dsHorizonText)
                .padding(.horizontal, 11)
                .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 6 : 0)
                .frame(minHeight: 34)
                .background(backgroundTint, in: pillShape)
                .background(Color.dsHorizonSurface, in: pillShape)
                .overlay(pillShape.stroke(Color.dsHorizonBorder, lineWidth: 1))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("today-sync-status")
            .accessibilityLabel("Data sync")
            .accessibilityValue(accessibilityValue(label))
            .accessibilityHint("Shows what happened and when the app tries again")
        }
    }

    /// A capsule at the regular 34 pt height that stays a soft rectangle
    /// when large text wraps the line.
    private var pillShape: RoundedRectangle { RoundedRectangle(cornerRadius: 17, style: .continuous) }

    /// VoiceOver hears the reason too, which the short pill leaves out.
    private func accessibilityValue(_ label: String) -> String {
        guard summary.cause != nil else { return label }
        return summary.headline + ", " + label
    }

    private var icon: String {
        // The same symbol as the Settings card: nothing is paused here.
        if summary.viewerOnly { return "eye" }
        switch status {
        case .accepted, .noData: return "checkmark"
        case .notConfigured: return "server.rack"
        case .disabled: return "pause.circle"
        case .retryPending, .partial: return summary.retryAt == nil ? "exclamationmark" : "clock"
        default: return "arrow.trianglehead.2.clockwise"
        }
    }

    private var tint: Color {
        switch status {
        case .accepted: return .dsGood
        case .error: return .dsDanger
        case .sending, .partial, .retryPending: return .dsWarn
        case .notConfigured, .noData, .disabled: return .dsHorizonTextSecondary
        }
    }

    private var backgroundTint: Color {
        status == .error ? .dsDangerBg.opacity(0.92) : .dsHorizonSurface
    }
}

private struct TodayHeroNarrativeCard: View {
    let briefing: BriefingResponse
    let history: [ReadinessPoint]
    @Binding var expandedStressFlag: String?
    let showsDetails: Bool

    private var hasNarrative: Bool {
        (briefing.headline?.title.isEmpty == false)
            || (briefing.readinessTip?.isEmpty == false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            if hasNarrative {
                HStack(alignment: .firstTextBaseline, spacing: .dsSpacingSm) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.dsAccent)
                        .frame(width: 24, height: 24)
                        .background(Color.dsAccent.opacity(0.12), in: Circle())
                    if let title = briefing.headline?.title, !title.isEmpty {
                        Text(title)
                            .font(.system(.title3, design: .default).weight(.semibold))
                            .foregroundStyle(Color.dsHorizonText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if briefing.dailyDecision == nil, let tip = briefing.readinessTip, !tip.isEmpty {
                Text(tip)
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if showsDetails {
                DisclosureGroup {
                    TodayHeroDetails(
                        briefing: briefing,
                        history: history,
                        expandedStressFlag: $expandedStressFlag
                    )
                    .padding(.top, .dsSpacingSm)
                } label: {
                    Text("Learn more")
                        .font(.dsBodySm.weight(.semibold))
                        .foregroundStyle(Color.dsAccent)
                }
                .tint(Color.dsAccent)
            }
        }
        .padding(.dsSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .todayFocusSurface()
    }
}

private struct TodayDailyPlanCard: View {
    let decision: DailyDecision
    let headline: HeadlineSignal?
    let aiResponse: AIBriefingResponse?
    let aiGenerating: Bool

    private var hasFreshPlan: Bool {
        guard let aiResponse,
              aiResponse.decisionId == decision.id,
              aiResponse.freshForDecision == true,
              let plan = aiResponse.plan else { return false }
        return TodayAIBriefingController.planHasContent(plan)
    }

    private var planTitle: String {
        if hasFreshPlan {
            let title = aiResponse?.plan?.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return title.isEmpty ? String(localized: "AI plan") : title
        }
        return decision.label ?? String(localized: "Plan for today")
    }

    private var planBody: String? {
        guard hasFreshPlan else { return decision.reason }
        return aiResponse?.plan?.body
    }

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            Label(hasFreshPlan ? "AI plan" : "Daily guidance",
                  systemImage: hasFreshPlan ? "sparkles" : "scope")
                .font(.dsBody.weight(.semibold))
                .foregroundStyle(Color.dsHorizonText)
            Text(planTitle)
                .font(.system(.title3, design: .default).weight(.semibold))
                .foregroundStyle(Color.dsHorizonText)
                .fixedSize(horizontal: false, vertical: true)
            if let planBody, !planBody.isEmpty {
                Text(planBody)
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let headline, !headline.title.isEmpty {
                Divider()
                    .overlay(Color.dsHorizonBorder)
                Label(headline.title, systemImage: "waveform.path.ecg")
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if hasFreshPlan, let aiResponse {
                Divider()
                    .overlay(Color.dsHorizonBorder)
                TodayLink {
                    TodayAIPlanDetail(response: aiResponse)
                } label: {
                    HStack {
                        Text("View AI insight")
                            .font(.dsBodySm.weight(.semibold))
                            .foregroundStyle(Color.dsAccent)
                        Spacer()
                        Image(systemName: "arrow.right")
                            .font(.dsCaption.weight(.semibold))
                            .accessibilityHidden(true)
                            .foregroundStyle(Color.dsAccent)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("today-ai-insight-details")
            }
            if !hasFreshPlan, let previous = aiResponse?.previous {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Previous AI insight").font(.dsCaption)
                    Text(verbatim: DisplayFormat.day(previous.sourceDate)).font(.dsCaption)
                    Text(previous.text).font(.dsBodySm)
                }.foregroundStyle(Color.dsHorizonTextSecondary)
            }
            if !hasFreshPlan && (aiGenerating || aiResponse?.generating == true || aiResponse?.freshForDecision == false) {
                Label("Detailed plan is updating", systemImage: "arrow.trianglehead.2.clockwise")
                    .font(.dsCaption.weight(.medium))
                    .foregroundStyle(Color.dsWarnText)
            }
        }
        .padding(.dsSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .todayFocusSurface()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("today-daily-plan")
    }
}

private struct TodayFocusSurface: ViewModifier {
    func body(content: Content) -> some View {
        content.horizonSurface(cornerRadius: 26)
    }
}

private struct TodayRecommendationSurface: ViewModifier {
    func body(content: Content) -> some View {
        content.horizonSurface(cornerRadius: 18)
    }
}

private extension View {
    func todayFocusSurface() -> some View { modifier(TodayFocusSurface()) }
    func todayRecommendationSurface() -> some View { modifier(TodayRecommendationSurface()) }
}

private struct TodayHeroDetails: View {
    let briefing: BriefingResponse
    let history: [ReadinessPoint]
    @Binding var expandedStressFlag: String?

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            if let headline = briefing.headline, !headline.detail.isEmpty {
                Text(headline.detail)
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .multilineTextAlignment(.leading)
            }

            if let energyBank = briefing.displayedEnergyBank {
                TodayEnergyBankDetailView(
                    energyBank: energyBank,
                    expandedStressFlag: $expandedStressFlag
                )
            }

            if !history.isEmpty {
                TodayReadinessSparkline(history: history)
                    .frame(height: 56)
            }
        }
    }
}

private struct TodayReadinessSparkline: View {
    let history: [ReadinessPoint]

    var body: some View {
        let points = history.compactMap { point -> (id: String, date: Date, score: Int)? in
            guard let date = try? Date(point.date, strategy: .iso8601.year().month().day()) else { return nil }
            return (point.id, date, point.score)
        }
        Chart(points, id: \.id) { point in
            LineMark(
                x: .value("Date", point.date),
                y: .value("Score", point.score)
            )
            .foregroundStyle(Color.dsAccent)
            .interpolationMethod(.catmullRom)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: 0...100)
        .dashboardChartAccessibility(DashboardChartAccessibility(
            title: String(localized: "Readiness trend"),
            series: [.init(name: String(localized: "Readiness"),
                           points: points.map { ($0.date, Double($0.score)) })]
        ))
    }
}

private struct TodayEnergyBankDetailView: View {
    let energyBank: EnergyBank
    @Binding var expandedStressFlag: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.dsHorizonTextSecondary.opacity(0.15))
                    RoundedRectangle(cornerRadius: 4)
                        .fill(todayVerdictColor(energyBank.actionVerdict))
                        .frame(width: geo.size.width * CGFloat(max(0, min(100, energyBank.current))) / 100)
                }
            }
            .frame(height: 8)
            if !energyBank.verdictReason.isEmpty {
                Text(energyBank.verdictReason)
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
            }
            HStack(spacing: .dsSpacingSm) {
                TodayEnergyDetail(label: "Drain so far", value: "\(energyBank.drainSoFar)")
                TodayEnergyDetail(label: "Strain", value: "\(energyBank.strain)")
            }
            if let details = energyBank.flagDetails, !details.isEmpty {
                TodayStressFlagChips(
                    details: details,
                    expandedStressFlag: $expandedStressFlag
                )
            }
        }
    }
}

private struct TodayEnergyDetail: View {
    let label: LocalizedStringKey
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
            Spacer(minLength: 4)
            Text(value)
                .font(.dsMono)
                .foregroundStyle(Color.dsHorizonTextSecondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.dsHorizonSurfaceTint.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

private struct TodayStressFlagChips: View {
    let details: [FlagDetail]
    @Binding var expandedStressFlag: String?

    private var visibleDetails: [FlagDetail] {
        details.filter {
            !$0.key.hasPrefix("imputed_") && !$0.label.isEmpty
        }
    }

    var body: some View {
        if !visibleDetails.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(visibleDetails) { detail in
                            TodayStressFlagChip(
                                detail: detail,
                                expandedStressFlag: $expandedStressFlag
                            )
                        }
                    }
                }
                if let expanded = expandedStressFlag,
                   let match = visibleDetails.first(where: { $0.key == expanded }) {
                    Text(match.description)
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .transition(.opacity)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

private struct TodayStressFlagChip: View {
    let detail: FlagDetail
    @Binding var expandedStressFlag: String?

    var body: some View {
        let style = todayStressFlagStyle(detail.key)
        Button {
            withAnimation(.snappy) {
                expandedStressFlag = (expandedStressFlag == detail.key) ? nil : detail.key
            }
        } label: {
            Text(detail.label)
                .font(.dsCaption.weight(.medium))
                .foregroundStyle(style.foreground)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(style.background))
                .overlay(
                    Capsule().strokeBorder(
                        style.foreground.opacity(0.4),
                        style: style.isDashed
                            ? StrokeStyle(lineWidth: 1, dash: [3, 2])
                            : StrokeStyle(lineWidth: 0)
                    )
                )
                // The visible chip stays compact; the tap target is 44 pt.
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(detail.label)
        .accessibilityHint(detail.description)
        .accessibilityAddTraits(expandedStressFlag == detail.key ? .isSelected : [])
    }
}

struct TodayAlertsBlock: View {
    let alerts: [Alert]

    var body: some View {
        VStack(spacing: .dsSpacingSm) {
            ForEach(criticalAlerts, id: \.text) { alert in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.dsDanger)
                        .accessibilityHidden(true)
                    Text(alert.text)
                        .font(.dsBodySm)
                        .foregroundStyle(Color.dsHorizonText)
                    Spacer(minLength: 0)
                }
                .padding(.dsSpacingSm)
                .dsCard()
            }
            if !watchAlerts.isEmpty {
                VStack(alignment: .leading, spacing: .dsSpacingSm) {
                    Label("Signals to watch", systemImage: "exclamationmark.circle")
                        .font(.dsBodySm.weight(.semibold))
                        .foregroundStyle(Color.dsWarnText)
                    ForEach(watchAlerts, id: \.text) { alert in
                        TodayWatchAlert(alert: alert)
                    }
                }
                .padding(.dsSpacingSm)
                .dsCard()
            }
        }
    }

    private var criticalAlerts: [Alert] {
        alerts.filter { $0.severity.lowercased() == "critical" }
    }

    private var watchAlerts: [Alert] {
        alerts.filter { $0.severity.lowercased() != "critical" }
    }
}

private struct TodayWatchAlert: View {
    let alert: Alert
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingXs) {
            Text(alert.text)
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .lineLimit(expanded ? nil : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !expanded {
                Button {
                    withAnimation(.snappy) { expanded = true }
                } label: {
                    Text("Show more")
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .font(.dsCaption.weight(.semibold))
                .foregroundStyle(Color.dsAccent)
                .buttonStyle(.plain)
            }
        }
    }
}

struct TodayAIInsightBlock: View {
    let response: AIBriefingResponse?
    let generating: Bool

    @ViewBuilder
    var body: some View {
        if let response, TodayAIBriefingController.hasContent(response) {
            TodayAIInsightExpanded(response: response)
        } else if generating {
            Label("Recommendation is updating", systemImage: "arrow.trianglehead.2.clockwise")
                .font(.dsCaption.weight(.medium))
                .foregroundStyle(Color.dsWarnText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.dsSpacing)
                .todayRecommendationSurface()
        }
    }
}

private struct TodayAIInsightExpanded: View {
    let response: AIBriefingResponse

    private var sections: TodayAISections { TodayAISections(response: response) }
    private var sleep: String { sections.sleep }
    private var yesterday: String { sections.yesterday }
    private var recovery: String { sections.recovery }
    private var recommendation: String { sections.recommendation }
    private var hasChunkedContent: Bool {
        !sleep.isEmpty || !yesterday.isEmpty || !recovery.isEmpty || !recommendation.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            HStack(alignment: .firstTextBaseline, spacing: .dsSpacingSm) {
                Label("Recommendation", systemImage: "sparkles")
                    .font(.dsBody.weight(.semibold))
                    .foregroundStyle(Color.dsHorizonText)
                Spacer(minLength: 0)
                if topicChips.count > 1 {
                    Text("\(topicChips.count) signals")
                        .font(.dsCaption.weight(.medium))
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                }
            }

            if let previous = response.previous {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Previous AI insight")
                    Text(verbatim: DisplayFormat.day(previous.sourceDate))
                    Text(response.generating ? "AI insight is updating" : "Previous context")
                }.font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
            }

            Text(primaryText)
                .font(.dsBodySm)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            if hasDetails {
                Divider()
                TodayLink {
                    TodayAIInsightDetail(sections: sections, topicChips: topicChips)
                } label: {
                    HStack {
                        Text("View details")
                            .font(.dsBodySm.weight(.semibold))
                            .foregroundStyle(Color.dsAccent)
                        Spacer()
                        Image(systemName: "arrow.right")
                            .font(.dsCaption.weight(.semibold))
                            .accessibilityHidden(true)
                            .foregroundStyle(Color.dsAccent)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.dsSpacing)
        .todayRecommendationSurface()
    }

    private var primaryText: String {
        [recommendation, recovery, sleep, yesterday, sections.fallback]
            .first(where: { !$0.isEmpty }) ?? ""
    }

    private var hasDetails: Bool {
        let visibleSections = [recommendation, recovery, sleep, yesterday].filter { !$0.isEmpty }
        // The preview is cut at two lines; a legacy fallback may hold the
        // whole joined insight, so it always opens the detail page.
        return visibleSections.count > 1 || !sections.fallback.isEmpty
    }

    private var topicChips: [TodayAIChip] {
        [
            TodayAIChip(icon: "sparkles", title: "Plan", tint: .dsAccent, isVisible: !recommendation.isEmpty),
            TodayAIChip(icon: "leaf.fill", title: "Recovery", tint: .dsCardio, isVisible: !recovery.isEmpty),
            TodayAIChip(icon: "moon.zzz", title: "Sleep", tint: .dsSleep, isVisible: !sleep.isEmpty),
            TodayAIChip(icon: "clock.arrow.circlepath", title: "Yesterday", tint: .dsActivity, isVisible: !yesterday.isEmpty),
        ].filter(\.isVisible)
    }
}

private struct TodayAIInsightDetail: View {
    let sections: TodayAISections
    let topicChips: [TodayAIChip]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: .dsSpacingLg) {
                if !topicChips.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(topicChips) { chip in
                                Label(chip.title, systemImage: chip.icon)
                                    .font(.dsCaption.weight(.medium))
                                    .foregroundStyle(chip.tint)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(chip.tint.opacity(0.10), in: Capsule())
                            }
                        }
                    }
                }

                if !sections.recommendation.isEmpty {
                    TodayAIBlock(icon: "sparkles", title: "Recommendation", tint: .dsAccent, text: sections.recommendation)
                }
                if !sections.recovery.isEmpty {
                    TodayAIBlock(icon: "leaf.fill", title: "Recovery", tint: .dsCardio, text: sections.recovery)
                }
                if !sections.sleep.isEmpty {
                    TodayAIBlock(icon: "moon.zzz", title: "Sleep", tint: .dsSleep, text: sections.sleep)
                }
                if !sections.yesterday.isEmpty {
                    TodayAIBlock(icon: "clock.arrow.circlepath", title: "Yesterday", tint: .dsActivity, text: sections.yesterday)
                }
                if sections.recommendation.isEmpty,
                   sections.recovery.isEmpty,
                   sections.sleep.isEmpty,
                   sections.yesterday.isEmpty,
                   !sections.fallback.isEmpty {
                    Text(sections.fallback)
                        .font(.dsBodySm)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(.dsSpacing)
        }
        .navigationTitle("Recommendation")
        .navigationBarTitleDisplayMode(.inline)
        .background(Color.dsHorizonBackground)
    }
}

private struct TodayAIPlanDetail: View {
    let response: AIBriefingResponse

    private var plan: AIBriefingPlan? { response.plan }
    private var sections: TodayAISections { TodayAISections(response: response) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: .dsSpacingLg) {
                VStack(alignment: .leading, spacing: .dsSpacingSm) {
                    Label("Today's AI plan", systemImage: "sparkles")
                        .font(.dsCaption.weight(.semibold))
                        .foregroundStyle(Color.dsAccent)
                    if let title = plan?.title, !title.isEmpty {
                        Text(title)
                            .font(.system(.title, design: .default).weight(.bold))
                            .foregroundStyle(Color.dsHorizonText)
                    }
                    if let body = plan?.body, !body.isEmpty {
                        Text(body)
                            .font(.dsBody)
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if hasReasons {
                    Divider()
                    Text("Why this fits today")
                        .font(.dsSubhead)
                        .foregroundStyle(Color.dsHorizonText)
                    VStack(spacing: 0) {
                        if !sections.recovery.isEmpty {
                            TodayAIInsightReason(icon: "leaf.fill", title: "Recovery", tint: .dsCardio, text: sections.recovery)
                        }
                        if !sections.sleep.isEmpty {
                            Divider().padding(.leading, 42)
                            TodayAIInsightReason(icon: "moon.zzz", title: "Sleep", tint: .dsSleep, text: sections.sleep)
                        }
                        if !sections.yesterday.isEmpty {
                            Divider().padding(.leading, 42)
                            TodayAIInsightReason(icon: "clock.arrow.circlepath", title: "Yesterday", tint: .dsActivity, text: sections.yesterday)
                        }
                    }
                    .horizonSurface()
                }

                if !sections.fallback.isEmpty, !hasReasons {
                    Text(sections.fallback)
                        .font(.dsBodySm)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.dsSpacing)
        }
        .background(Color.dsHorizonBackground)
        .navigationTitle("AI insight")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var hasReasons: Bool {
        !sections.recovery.isEmpty || !sections.sleep.isEmpty || !sections.yesterday.isEmpty
    }
}

private struct TodayAIInsightReason: View {
    let icon: String
    let title: LocalizedStringKey
    let tint: Color
    let text: String
    @State private var expanded = false

    var body: some View {
        Button {
            withAnimation(.snappy) { expanded.toggle() }
        } label: {
            HStack(alignment: .top, spacing: .dsSpacingSm) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 26, height: 26)
                    .background(tint.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.dsBodySm.weight(.semibold))
                        .foregroundStyle(Color.dsHorizonText)
                    Text(text)
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .lineLimit(expanded ? nil : 2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .padding(.top, 4)
            }
            .padding(.dsSpacing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows more detail")
    }
}

/// Blocks of the legacy AI briefing as the server sends them (structured
/// `sleep` / `yesterday` / `recovery` / `recommendation` fields, health_dashboard
/// #86). The client no longer splits the joined `insight` text by headings:
/// when no structured field is present, `insight` is shown verbatim as one
/// fallback block.
struct TodayAISections {
    let sleep: String
    let yesterday: String
    let recovery: String
    let recommendation: String
    let fallback: String

    init(response: AIBriefingResponse) {
        if let previous = response.previous, response.freshForDecision != true {
            sleep = ""
            yesterday = ""
            recovery = ""
            recommendation = ""
            fallback = previous.text
            return
        }
        sleep = Self.cleaned(response.sleep)
        yesterday = Self.cleaned(response.yesterday)
        recovery = Self.cleaned(response.recovery)
        recommendation = Self.cleaned(response.recommendation)
        let hasStructured = !(sleep.isEmpty && yesterday.isEmpty && recovery.isEmpty && recommendation.isEmpty)
        fallback = hasStructured ? "" : Self.cleaned(response.insight)
    }

    private static func cleaned(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

private struct TodayAIChip: Identifiable {
    var id: String { icon }
    let icon: String
    let title: LocalizedStringKey
    let tint: Color
    let isVisible: Bool
}

private struct TodayAIBlock: View {
    let icon: String
    let title: LocalizedStringKey
    let tint: Color
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(tint)
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 18)
                Text(title)
                    .font(.dsBodySm.weight(.semibold))
                    .foregroundStyle(Color.dsHorizonText)
                    .textCase(.uppercase)
            }
            Text(text)
                .font(.dsBodySm)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 26)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct TodayOverviewBlock: View {
    let sections: [BriefingSection]
    @Binding var selection: TabSelection

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            SectionHeader(title: "Health overview")
            DashboardStack(alignment: .center, spacing: 0) {
                ForEach(Array(sections.enumerated()), id: \.element.id) { idx, section in
                    VStack(spacing: 0) {
                        if idx > 0 { Divider().padding(.leading, .dsSpacing) }
                        TodayOverviewSectionLink(section: section, selection: $selection)
                    }
                    .dashboardCard()
                }
            }
            .horizonSurface()
        }
    }
}

private struct TodayOverviewSectionLink: View {
    let section: BriefingSection
    @Binding var selection: TabSelection

    var body: some View {
        if section.key == "sleep" {
            Button {
                selection = .sleep
            } label: {
                TodayOverviewSectionRow(section: section)
            }
            .buttonStyle(.plain)
        } else {
            TodayLink { SectionDetailView(sectionKey: section.key) } label: {
                TodayOverviewSectionRow(section: section)
            }
            .buttonStyle(.plain)
        }
    }
}

private struct TodayOverviewSectionRow: View {
    let section: BriefingSection

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            HStack(spacing: .dsSpacingSm) {
                Text(section.title)
                    .font(.dsSubhead)
                    .foregroundStyle(Color.dsHorizonText)
                todaySectionStatusBadge(section)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .font(.dsCaption.weight(.semibold))
                    .accessibilityHidden(true)
            }

            if !section.summary.isEmpty {
                Text(section.summary)
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
            }
        }
        .padding(.dsSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TodayStressFlagStyle {
    let foreground: Color
    let background: Color
    let isDashed: Bool
}

private func todayStressFlagStyle(_ key: String) -> TodayStressFlagStyle {
    switch key {
    case "illness_signature":
        return .init(foreground: .dsDangerText, background: .dsDangerBg, isDashed: false)
    case "recovery_debt":
        return .init(foreground: .dsWarnText, background: .dsWarnBg, isDashed: false)
    case "parasympathetic_rebound":
        return .init(foreground: .dsCardio, background: .dsCardio.opacity(0.12), isDashed: false)
    case "stale_stress", "calibration_warmup":
        return .init(foreground: .dsHorizonTextSecondary, background: Color.clear, isDashed: true)
    default:
        return .init(foreground: .dsHorizonTextSecondary, background: Color.dsHorizonSurfaceTint.opacity(0.6), isDashed: false)
    }
}

@ViewBuilder
private func todaySectionStatusBadge(_ section: BriefingSection) -> some View {
    if let label = section.statusLabel, !label.isEmpty {
        DSStatusBadge(verbatim: label, status: todayBadgeStatus(section.status))
    } else {
        if let title = todayStatusTitle(section.status) {
            DSStatusBadge(text: title, status: todayBadgeStatus(section.status))
        } else {
            DSStatusBadge(verbatim: section.status.capitalized, status: todayBadgeStatus(section.status))
        }
    }
}

/// Literal catalog keys for the known server status codes; unknown codes
/// are shown as sent.
private func todayStatusTitle(_ status: String) -> LocalizedStringKey? {
    switch status.lowercased() {
    case "good": return "Good"
    case "fair": return "Fair"
    case "low": return "Low"
    case "optimal": return "Optimal"
    default: return nil
    }
}

private func todayBadgeStatus(_ status: String) -> DSStatusBadge.Status {
    switch status {
    case "good": return .good
    case "fair": return .warn
    case "low":  return .danger
    default:     return .neutral
    }
}

private func todayVerdictColor(_ verdict: String) -> Color {
    switch verdict {
    case "push_hard":       return .dsGood
    case "moderate":        return .dsAccent
    case "active_recovery": return .dsWarn
    case "rest":            return .dsDanger
    default:                return .dsHorizonTextSecondary
    }
}

enum TodayDomainPresentation {
    /// `Data needs updating · 6 Dec` for stale or partial data from an earlier
    /// day; the plain label for any other state or for today's data.
    static func dataStateText(_ label: String, state: String, asOf: String?, today: String,
                              locale: Locale = DisplayFormat.locale) -> String {
        guard state == "stale" || state == "partial" else { return label }
        return LatestDating.labeled(label, date: asOf, today: today, locale: locale)
    }
}
