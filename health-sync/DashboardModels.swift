import Foundation

// MARK: - Briefing (rich Today payload from /api/health-briefing)

struct BriefingResponse: Decodable, Sendable {
    let date: String
    let greeting: String?
    let overall: String?

    let headline: HeadlineSignal?
    let sections: [BriefingSection]?
    let highlights: [BriefingDetail]?

    let readinessScore: Int?
    let readinessLabel: String?
    /// Stable band key from the server (`health_dashboard` PR #85):
    /// `optimal` / `fair` / `low`. iOS maps it to a DS colour token;
    /// fallback to local thresholds (70/40) when an older server omits
    /// the field — note those legacy thresholds are stale (server uses
    /// 80/50), so once the server PR is live the bands here are the
    /// authoritative ones.
    let readinessBand: String?
    let readinessTip: String?
    let recoveryPct: Int?
    let readinessToday: Int?
    let readinessTodayLabel: String?
    let readinessTodayBand: String?
    let dailyDecision: DailyDecision?

    let correlation: [CorrelationPoint]?
    let insights: [Insight]?
    let alerts: [Alert]?

    let sleep: SleepAnalysis?
    let metricCards: [MetricCard]?
    let energyBank: EnergyBank?
    /// Optional; carries the "Why?" key for the sleep score.
    let sleepQuality: SleepQuality?

    /// Planned: Gemini-generated narrative. Currently absent from API
    /// (server change required); decoded as nil until backend exposes it.
    let aiInsight: String?

    /// Present when `GET /api/explanations/{key}` can explain today's
    /// readiness. Absent on older servers; the "Why?" entry point then hides.
    let readinessExplanationKey: String?

    /// Optional (server PR #371); each decodes leniently, so an older server
    /// or a malformed value leaves it nil and the briefing still loads.
    struct Serving: Decodable, Sendable { let status: String }
    var servingRaw: Lenient<Serving>? = nil
    var bankStatusRaw: Lenient<String>? = nil
    var todayRaw: Lenient<String>? = nil
    var readinessLatestRaw: Lenient<DatedValue>? = nil
    struct Guidance: Decodable, Sendable {
        let action: String
        let label: String
        let reason: String
    }
    var guidanceRaw: Lenient<Guidance>? = nil
    var reserveRaw: Lenient<Int>? = nil
    var energyLatestRaw: Lenient<DatedValue>? = nil

    /// The server's calendar day for "today" (`today`), when it sends one.
    var today: String? { LatestDating.day(todayRaw?.value) }
    /// "Today" for every dated-value rule: the new field, else `date`.
    var effectiveToday: String { today ?? date }
    /// The latest recovery score and its day, whether or not it is today's.
    var readinessLatest: DatedValue? { readinessLatestRaw?.value }
    /// The latest energy value and its day, whether or not it is today's.
    var energyLatest: DatedValue? { energyLatestRaw?.value }

    var displayedEnergyBank: EnergyBank? {
        guard bankStatusRaw?.value != "stale", var bank = energyBank else { return nil }
        if let guidance = guidanceRaw?.value, !guidance.action.isEmpty,
           bank.actionVerdict != "insufficient_data" {
            bank.actionVerdict = guidance.action
            bank.verdictLabel = guidance.label
            bank.verdictReason = guidance.reason
        }
        return bank
    }
    var standaloneEnergy: DatedValue? {
        guard displayedEnergyBank == nil else { return nil }
        if bankStatusRaw?.value != "stale", let reserve = reserveRaw?.value {
            return DatedValue(value: Double(reserve), date: date)
        }
        return energyLatest
    }
    var displayedEnergyDate: String? {
        guard let bank = displayedEnergyBank else { return standaloneEnergy?.date }
        return LatestDating.day(bank.valueDate) ?? date
    }
    var displayedRecovery: DatedValue? {
        let status = servingRaw?.value?.status
        if status == "missing" || status == "stale" { return readinessLatest }
        if let score = readinessToday ?? recoveryPct {
            return DatedValue(value: Double(score), date: date)
        }
        return readinessLatest
    }

    enum CodingKeys: String, CodingKey {
        case date, greeting, overall, headline, sections, highlights
        case servingRaw = "readiness_serving"
        case bankStatusRaw = "energy_bank_status"
        case todayRaw = "today"
        case readinessLatestRaw = "readiness_latest"
        case guidanceRaw = "today_guidance"
        case reserveRaw = "energy_bank_current"
        case energyLatestRaw = "energy_latest"
        case readinessExplanationKey = "readiness_explanation_key"
        case readinessScore      = "readiness_score"
        case readinessLabel      = "readiness_label"
        case readinessBand       = "readiness_band"
        case readinessTip        = "readiness_tip"
        case recoveryPct         = "recovery_pct"
        case readinessToday      = "readiness_today"
        case readinessTodayLabel = "readiness_today_label"
        case readinessTodayBand  = "readiness_today_band"
        case dailyDecision = "daily_decision"
        case correlation, insights, alerts, sleep
        case metricCards = "metric_cards"
        case energyBank = "energy_bank"
        case sleepQuality = "sleep_quality"
        case aiInsight = "ai_insight"
    }
}

/// The server-owned daily mode and its deterministic fallback explanation.
/// Every field is optional so older briefing payloads remain decodable.
struct DailyDecision: Decodable, Sendable {
    let id: String?
    let mode: String?
    let label: String?
    let reason: String?
    let signalKeys: [String]?

    enum CodingKeys: String, CodingKey {
        case id, mode, label, reason
        case signalKeys = "signal_keys"
    }
}

struct HeadlineSignal: Decodable, Sendable {
    let key: String
    let severity: String
    let title: String
    let detail: String
    let metrics: [HeadlineMetricDelta]?
}

struct HeadlineMetricDelta: Decodable, Sendable {
    let metric: String
    let value: Double
    let baseline: Double
    let deltaAbs: Double
    let deltaPct: Double
    let zScore: Double
    let unit: String

    enum CodingKeys: String, CodingKey {
        case metric, value, baseline, unit
        case deltaAbs = "delta_abs"
        case deltaPct = "delta_pct"
        case zScore = "z_score"
    }
}

/// `sleep_quality` of the briefing. Only the explanation entry point is read;
/// a malformed object decodes to nil key rather than failing the briefing.
struct SleepQuality: Decodable, Sendable {
    let explanationKey: String?
    /// Server-computed score, 0-100; nil when absent.
    let scorePct: Int?

    enum CodingKeys: String, CodingKey {
        case explanationKey = "explanation_key"
        case scorePct = "score_pct"
    }

    init(explanationKey: String? = nil, scorePct: Int? = nil) {
        self.explanationKey = explanationKey
        self.scorePct = scorePct
    }

    init(from decoder: Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        self.init(explanationKey: ExplanationKey.normalized(try? c?.decodeIfPresent(String.self, forKey: .explanationKey)),
                  scorePct: try? c?.decodeIfPresent(Int.self, forKey: .scorePct))
    }
}

extension BriefingResponse {
    /// "Why?" keys; nil hides the entry point (older servers).
    var energyExplanationKey: String? { ExplanationKey.normalized(displayedEnergyBank?.explanationKey) }
    var sleepScoreExplanationKey: String? { ExplanationKey.normalized(sleepQuality?.explanationKey) }

    /// The server explains `sleep_score` only for the briefing's own date, so
    /// the Sleep screen shows the entry for that night only.
    func sleepScoreExplanationKey(forNight date: String) -> String? {
        self.date == date ? sleepScoreExplanationKey : nil
    }
}

struct EnergyBank: Decodable, Sendable {
    let capacity: Int
    let current: Int
    let drainSoFar: Int
    let strain: Int
    let stress: Int
    /// Stable verdict key — used for the chip colour mapping only.
    /// `push_hard` / `moderate` / `active_recovery` / `rest` today,
    /// open enum so the server can introduce new values without
    /// breaking decode.
    var actionVerdict: String
    /// Localized rendering of `actionVerdict` from the server's i18n
    /// (`health_dashboard` PR #84). Falls back to `actionVerdict`
    /// when an older server omits the field.
    var verdictLabel: String?
    var verdictReason: String
    let components: [EnergyBankComponent]?
    /// Multi-channel stress signals from the server's v2.2 methodology.
    /// `flag_details` carries server-localized chip text (`label` +
    /// `description`) per `health_dashboard` PR #84. The companion raw
    /// `flags` array is kept for backward compatibility but iOS reads
    /// chip content exclusively from `flagDetails`. `imputed_*` flags
    /// surface via the Today card's imputed banner instead — chip
    /// renderer filters them out.
    let flagDetails: [FlagDetail]?
    /// Optional "Why?" key (`energy`); absent on older servers.
    let explanationKey: String?
    /// Morning level as the server recorded it; absent when the server
    /// could not record it (e.g. the bank went below zero) or is older.
    var valueDate: String? = nil
    let morningLevel: Int?

    enum CodingKeys: String, CodingKey {
        case capacity, current, strain, stress, components
        case explanationKey = "explanation_key"
        case valueDate = "value_date"
        case morningLevel  = "morning_level"
        case drainSoFar    = "drain_so_far"
        case actionVerdict = "action_verdict"
        case verdictLabel  = "verdict_label"
        case verdictReason = "verdict_reason"
        case flagDetails   = "flag_details"
    }
}

/// One server-localized stress-flag chip. `key` is the stable
/// identifier; `label` and `description` are pre-translated. New flag
/// keys appearing in a future server release render with correct text
/// without an iOS update; the chip's *visual style* (colour, dashed
/// border) is still keyed off `key` by `stressFlagStyle(_:)` and
/// gracefully degrades to the neutral default for unknown keys.
struct FlagDetail: Decodable, Sendable, Hashable, Identifiable {
    var id: String { key }
    let key: String
    let label: String
    let description: String
}

struct EnergyBankComponent: Decodable, Sendable {
    let name: String
    let value: Int
    let note: String
}

struct BriefingSection: Decodable, Sendable, Identifiable {
    var id: String { key }
    let key: String
    let title: String
    let icon: String?
    /// Stable status enum (`good` / `fair` / `low`) — used for badge colour.
    let status: String
    /// Localized rendering of `status` from the server (`health_dashboard`
    /// PR #84). Falls back to `status` capitalised when an older server
    /// omits the field.
    let statusLabel: String?
    let summary: String
    let details: [BriefingDetail]?

    enum CodingKeys: String, CodingKey {
        case key, title, icon, status, summary, details
        case statusLabel = "status_label"
    }
}

struct BriefingDetail: Decodable, Sendable, Hashable {
    let label: String
    let value: String
    let note: String?
    let trend: String?
}

struct MetricCard: Decodable, Sendable, Identifiable {
    var id: String { metric }
    let name: String
    let metric: String
    let value: String
    let unit: String
    let trendPct: Double?
    let trendLabel: String?
    let trendStatus: String?
    let trend7dPct: Double?
    let trend7dLabel: String?
    let trend7dStatus: String?
    let trend30dPct: Double?
    let trend30dLabel: String?
    let trend30dStatus: String?
    /// Day the card's value belongs to (server PR #371); nil on older servers.
    var asOfRaw: Lenient<String>? = nil
    var asOf: String? { LatestDating.day(asOfRaw?.value) }

    enum CodingKeys: String, CodingKey {
        case name, metric, value, unit
        case asOfRaw = "as_of"
        case trendPct = "trend_pct"
        case trendLabel = "trend_label"
        case trendStatus = "trend_status"
        case trend7dPct = "trend_7d_pct"
        case trend7dLabel = "trend_7d_label"
        case trend7dStatus = "trend_7d_status"
        case trend30dPct = "trend_30d_pct"
        case trend30dLabel = "trend_30d_label"
        case trend30dStatus = "trend_30d_status"
    }
}

struct Alert: Decodable, Sendable, Hashable {
    let text: String
    let severity: String
    let metric: String?
}

struct Insight: Decodable, Sendable, Hashable {
    let text: String
    let type: String
}

struct CorrelationPoint: Decodable, Sendable {
    let date: String
    let load: Double
    let hrv: Double
}

struct SleepAnalysis: Decodable, Sendable {
    let nights: Int
    let totalAvg: Double
    let deepAvg: Double
    let remAvg: Double
    let awakeAvg: Double
    let efficiency: Double
    let sources: [SleepSourceSummary]?

    enum CodingKeys: String, CodingKey {
        case nights, efficiency, sources
        case totalAvg = "total_avg"
        case deepAvg = "deep_avg"
        case remAvg = "rem_avg"
        case awakeAvg = "awake_avg"
    }
}

struct SleepSourceSummary: Decodable, Sendable, Identifiable {
    var id: String { source }
    let source: String
    let total: Double
    let deep: Double
    let rem: Double
    let core: Double
    let awake: Double
}

// MARK: - AI briefing (separate endpoint, never blocks)

/// Response from `/api/ai-briefing`. The narrative now lives in its own
/// endpoint so a cold cache doesn't block `/api/health-briefing`. Clients
/// poll this endpoint until `generating == false` and `insight != ""`.
///
/// `disabled == true` means the tenant has no Gemini API key configured —
/// the AI section should be hidden entirely rather than left in a loading
/// state forever.
struct AIBriefingResponse: Decodable, Sendable {
    let date: String
    let lang: String
    /// Joined SLEEP / YESTERDAY / RECOVERY / RECOMMENDATION text.
    /// Empty when cache is cold or AI is disabled. Kept for backward
    /// compat and used as the renderer fallback when the structured
    /// fields below are all empty (very old server, or an LLM run that
    /// produced no recognised headers).
    let insight: String
    /// Per-block server-pre-chunked text (`health_dashboard` PR #86).
    /// Each is independently optional: a typical morning ships all four
    /// non-empty; a cold cache or partial generation ships some empty.
    /// iOS renders exactly the blocks that are non-empty, in this
    /// fixed order; new server-side blocks would need an iOS update —
    /// open follow-up if the LLM prompt grows a 5th section.
    let sleep: String?
    let yesterday: String?
    let recovery: String?
    let recommendation: String?
    /// Per-block dict keyed by uppercase block name. Pre-PR-#86 callers
    /// (web dashboard template) still use this; iOS reads the lowercase
    /// top-level fields above and ignores `blocks`. Kept for backward
    /// compat.
    let blocks: [String: String]
    /// True when the server is currently regenerating the briefing in a
    /// background goroutine. Clients should keep polling until this flips
    /// to false.
    let generating: Bool
    /// True when the tenant has no AI configured.
    let disabled: Bool
    let decisionId: String?
    let freshForDecision: Bool?
    let updatedAt: String?
    let plan: AIBriefingPlan?
    let previous: PreviousAIBriefing?

    enum CodingKeys: String, CodingKey {
        case date, lang, insight, sleep, yesterday, recovery, recommendation, blocks
        case generating, disabled
        case decisionId = "decision_id"
        case freshForDecision = "fresh_for_decision"
        case updatedAt = "updated_at"
        case plan, previous
    }
}

struct PreviousAIBriefing: Decodable, Sendable {
    let sourceDate: String
    let text: String
    let generatedAt: String?
    enum CodingKeys: String, CodingKey {
        case text
        case sourceDate = "source_date"
        case generatedAt = "generated_at"
    }
}

struct AIBriefingPlan: Decodable, Sendable {
    let title: String?
    let body: String?
    let evidenceKeys: [String]?

    enum CodingKeys: String, CodingKey {
        case title, body
        case evidenceKeys = "evidence_keys"
    }
}

// MARK: - Today insights (server-owned three-domain contract)

/// Additive, today-only response. The server owns the observations,
/// confidence, destinations, and any action text; open string enums keep an
/// older client compatible with a newer server vocabulary.
struct TodayInsightsResponse: Decodable, Sendable {
    let briefing: BriefingResponse?
    let screen: ScreenResponse?
    let dayStory: DaySummary?
    let date: String
    let decisionID: String
    let snapshotVersion: String
    let updatedAt: String?
    let generation: TodayInsightsGeneration
    let primary: TodayInsight
    let aiInsight: TodayAIInsight?
    let domains: [TodayInsightDomain]
    let evidence: [TodayInsightEvidence]
    let changes: [TodayInsightChange]
    let hasMore: Bool?
    /// Insights v2 (§12 of the semantic plan). All optional: an older server
    /// omits them and Today keeps its previous layout. A malformed field or
    /// element is dropped instead of failing the whole response.
    let verdict: TodayVerdict?
    let monitor: [TodayMonitorTile]
    let findings: [TodayFinding]
    let lines: [TodayFinding]
    let evening: TodayEvening?

    enum CodingKeys: String, CodingKey {
        case aiInsight = "ai_insight"
        case date, briefing, screen, generation, primary, domains, evidence, changes
        case dayStory = "day_story"
        case verdict, monitor, findings, lines, evening
        case decisionID = "decision_id"
        case snapshotVersion = "snapshot_version"
        case updatedAt = "updated_at"
        case hasMore = "has_more"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        date = try container.decode(String.self, forKey: .date)
        decisionID = try container.decode(String.self, forKey: .decisionID)
        snapshotVersion = try container.decode(String.self, forKey: .snapshotVersion)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        generation = try container.decode(TodayInsightsGeneration.self, forKey: .generation)
        primary = try container.decode(TodayInsight.self, forKey: .primary)
        aiInsight = try? container.decode(TodayAIInsight.self, forKey: .aiInsight)
        domains = try container.decodeIfPresent([TodayInsightDomain].self, forKey: .domains) ?? []
        evidence = try container.decodeIfPresent([TodayInsightEvidence].self, forKey: .evidence) ?? []
        changes = try container.decodeIfPresent([TodayInsightChange].self, forKey: .changes) ?? []
        hasMore = try container.decodeIfPresent(Bool.self, forKey: .hasMore)
        let capture = try? container.decode(BriefingResponse.self, forKey: .briefing)
        briefing = capture?.date == date ? capture : nil
        let view = try? container.decode(ScreenResponse.self, forKey: .screen)
        if let view, briefing != nil, view.enabled, view.key == "today", view.date == date,
           view.catalog == 5, view.hasRenderableHero, view.renderableBlocks.contains(where: { $0.id == "today.verdict" }) {
            screen = view
        } else {
            screen = nil
        }
        dayStory = try? container.decode(DaySummary.self, forKey: .dayStory)
        verdict = (try? container.decodeIfPresent(TodayVerdict.self, forKey: .verdict)) ?? nil
        monitor = Self.lossy(TodayMonitorTile.self, container, .monitor)
        findings = Self.lossy(TodayFinding.self, container, .findings)
        lines = Self.lossy(TodayFinding.self, container, .lines)
        evening = (try? container.decodeIfPresent(TodayEvening.self, forKey: .evening)) ?? nil
    }

    private static func lossy<T: Decodable>(_ type: T.Type, _ container: KeyedDecodingContainer<CodingKeys>,
                                            _ key: CodingKeys) -> [T] {
        ((try? container.decodeIfPresent([LossyDecodable<T>].self, forKey: key)) ?? nil)?.compactMap(\.value) ?? []
    }

    /// The v2 screen renders only with a verdict; without one Today keeps the
    /// previous layout so an older server or a failed revision changes nothing.
    var usesVerdictLayout: Bool { verdict != nil }
}

struct TodayInsightsGeneration: Decodable, Sendable {
    let narrativeMode: String?
    let slots: [TodayInsightSlot]?
    let state: String
    let freshForSnapshot: Bool
    let retryAfterSeconds: Int?

    enum CodingKeys: String, CodingKey {
        case narrativeMode = "narrative_mode"
        case slots
        case state
        case freshForSnapshot = "fresh_for_snapshot"
        case retryAfterSeconds = "retry_after_seconds"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        narrativeMode = try? container.decode(String.self, forKey: .narrativeMode)
        state = (try? container.decode(String.self, forKey: .state)) ?? "unknown"
        freshForSnapshot = (try? container.decode(Bool.self, forKey: .freshForSnapshot)) ?? false
        retryAfterSeconds = try? container.decode(Int.self, forKey: .retryAfterSeconds)
        // A malformed slot list must not fall back to aggregate approval.
        if container.contains(.slots), (try? container.decodeNil(forKey: .slots)) != true {
            slots = (try? container.decode([TodayInsightSlot].self, forKey: .slots)) ?? []
        } else {
            slots = nil
        }
    }
}

struct TodayInsight: Decodable, Sendable {
    let state: String
    let title: String
    let observation: String
    let meaning: String
    let nextStep: TodayInsightAction?
    let evidenceIDs: [String]
    let fallback: Bool

    enum CodingKeys: String, CodingKey {
        case state, title, observation, meaning, fallback
        case nextStep = "next_step"
        case evidenceIDs = "evidence_ids"
    }
}

struct TodayInsightAction: Decodable, Sendable, Equatable {
    let id: String
    let text: String
}

struct TodayInsightDomain: Decodable, Sendable, Identifiable {
    var id: String { key }
    let key: String
    let band: String
    let dataState: String
    let confidence: String?
    let asOf: String?
    let summary: String
    let insight: TodayInsight
    let aiInsight: TodayAIInsight?
    let destination: TodayInsightDestination

    enum CodingKeys: String, CodingKey {
        case aiInsight = "ai_insight"
        case key, band, confidence, summary, insight, destination
        case dataState = "data_state"
        case asOf = "as_of"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(String.self, forKey: .key)
        band = try container.decode(String.self, forKey: .band)
        dataState = try container.decode(String.self, forKey: .dataState)
        confidence = try container.decodeIfPresent(String.self, forKey: .confidence)
        asOf = try container.decodeIfPresent(String.self, forKey: .asOf)
        summary = try container.decode(String.self, forKey: .summary)
        insight = try container.decode(TodayInsight.self, forKey: .insight)
        aiInsight = try? container.decode(TodayAIInsight.self, forKey: .aiInsight)
        destination = try container.decode(TodayInsightDestination.self, forKey: .destination)
    }
}

struct TodayInsightEvidence: Decodable, Sendable, Identifiable {
    let id: String
    let domain: String
    let observedAt: String?
    let comparisonPeriod: String?
    let comparison: String?
    let dataState: String
    let confidence: String?
    let destination: TodayInsightDestination

    enum CodingKeys: String, CodingKey {
        case id, domain, comparison, confidence, destination
        case observedAt = "observed_at"
        case comparisonPeriod = "comparison_period"
        case dataState = "data_state"
    }
}

struct TodayInsightChange: Decodable, Sendable, Identifiable {
    let id: String
    let domain: String
    let severity: String
    let title: String
    let detail: String
    let evidenceIDs: [String]
    let destination: TodayInsightDestination

    enum CodingKeys: String, CodingKey {
        case id, domain, severity, title, detail, destination
        case evidenceIDs = "evidence_ids"
    }
}

struct TodayInsightDestination: Decodable, Sendable, Equatable {
    let kind: String
    let id: String
}

/// Verdict of the day: a title for the part of the day, one reason, the one
/// action of the screen and when it was assessed. Every text is localized by
/// the server; states and reasons stay open strings so a newer vocabulary
/// never fails decoding.
struct TodayVerdict: Decodable, Sendable, Equatable {
    /// ready, preliminary, night, waiting_sleep, stale_watch, no_measurements,
    /// updating, or a future value. Anything other than ready renders as a calm status.
    let state: String
    let mode: String?
    let title: String
    let dayPart: String?
    let reason: String?
    let action: TodayInsightAction?
    let readiness: Int?
    let assessedAt: String?
    let assessedLabel: String?
    let updatedAt: String?
    let updateReason: String?
    let updateLabel: String?
    let reasonFindingKey: String?
    /// Server-localized quiet label ("Preliminary") of a preliminary verdict.
    let badge: String?

    static let knownStates: Set<String> = ["ready", "preliminary", "night", "waiting_sleep", "stale_watch", "no_measurements", "updating"]

    var isReady: Bool { state == "ready" }
    /// Morning verdict before the night's sleep arrived: laid out like ready.
    var isPreliminary: Bool { state == "preliminary" }
    /// Before the usual wake time: title and one calm line, no action.
    var isNight: Bool { state == "night" }

    enum CodingKeys: String, CodingKey {
        case state, mode, title, reason, action, readiness, badge
        case dayPart = "day_part"
        case assessedAt = "assessed_at"
        case assessedLabel = "assessed_label"
        case updatedAt = "updated_at"
        case updateReason = "update_reason"
        case updateLabel = "update_label"
        case reasonFindingKey = "reason_finding_key"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = (try? c.decode(String.self, forKey: .state)) ?? "unknown"
        mode = Self.text(c, .mode)
        title = Self.text(c, .title) ?? ""
        dayPart = Self.text(c, .dayPart)
        reason = Self.text(c, .reason)
        action = (try? c.decodeIfPresent(TodayInsightAction.self, forKey: .action)) ?? nil
        readiness = (try? c.decodeIfPresent(Int.self, forKey: .readiness)) ?? nil
        assessedAt = Self.text(c, .assessedAt)
        assessedLabel = Self.text(c, .assessedLabel)
        updatedAt = Self.text(c, .updatedAt)
        updateReason = Self.text(c, .updateReason)
        updateLabel = Self.text(c, .updateLabel)
        reasonFindingKey = Self.text(c, .reasonFindingKey)
        badge = Self.text(c, .badge)
    }

    /// Missing, null, mistyped or blank text all read as absent.
    private static func text(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> String? {
        guard let value = (try? c.decodeIfPresent(String.self, forKey: key)) ?? nil,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
}

/// One tile of the health monitor. The value, the personal range and the
/// status word all come from the server; the client only places the dot.
struct TodayMonitorTile: Decodable, Sendable, Equatable, Identifiable {
    var id: String { key }
    let key: String
    let label: String
    let value: Double?
    let valueText: String?
    let unit: String?
    let usualLow: Double?
    let usualHigh: Double?
    let rangeText: String?
    /// usual, above, below, insufficient, partial, or a future value.
    let state: String
    let stateLabel: String
    let adverse: Bool
    /// A deviation in the metric's good direction (server-computed; absent
    /// from older servers, so it defaults to false and the tile stays neutral).
    let favorable: Bool
    let asOf: String?
    let note: String?
    let explanationKey: String?

    enum CodingKeys: String, CodingKey {
        case key, label, value, unit, state, adverse, favorable, note
        case valueText = "value_text"
        case usualLow = "usual_low"
        case usualHigh = "usual_high"
        case rangeText = "range_text"
        case stateLabel = "state_label"
        case asOf = "as_of"
        case explanationKey = "explanation_key"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // A tile without a key cannot be identified; drop it.
        key = try c.decode(String.self, forKey: .key)
        label = (try? c.decode(String.self, forKey: .label)) ?? ""
        value = (try? c.decodeIfPresent(Double.self, forKey: .value)) ?? nil
        valueText = (try? c.decodeIfPresent(String.self, forKey: .valueText)) ?? nil
        unit = (try? c.decodeIfPresent(String.self, forKey: .unit)) ?? nil
        usualLow = (try? c.decodeIfPresent(Double.self, forKey: .usualLow)) ?? nil
        usualHigh = (try? c.decodeIfPresent(Double.self, forKey: .usualHigh)) ?? nil
        rangeText = (try? c.decodeIfPresent(String.self, forKey: .rangeText)) ?? nil
        state = (try? c.decode(String.self, forKey: .state)) ?? "unknown"
        stateLabel = (try? c.decode(String.self, forKey: .stateLabel)) ?? ""
        adverse = (try? c.decodeIfPresent(Bool.self, forKey: .adverse)) ?? false
        favorable = (try? c.decodeIfPresent(Bool.self, forKey: .favorable)) ?? false
        asOf = (try? c.decodeIfPresent(String.self, forKey: .asOf)) ?? nil
        note = (try? c.decodeIfPresent(String.self, forKey: .note)) ?? nil
        explanationKey = ExplanationKey.normalized((try? c.decodeIfPresent(String.self, forKey: .explanationKey)) ?? nil)
    }

    /// The value as the tile shows it: the server's formatted `value_text`
    /// whenever present; otherwise the number in the app's locale with the
    /// server's (already localized) unit.
    var displayValue: String { displayValue(locale: DisplayFormat.locale) }

    func displayValue(locale: Locale) -> String {
        if let valueText, !valueText.isEmpty { return valueText }
        guard let value else { return "—" }
        let number = DisplayFormat.number(value, locale: locale)
        guard let unit, !unit.isEmpty else { return number }
        return "\(number) \(unit)"
    }

    /// Where the dot sits on the mini bar, 0...1. The usual range spans the
    /// middle half of the track; values far outside pin to the ends. Nil when
    /// the server sent no value or no usable range.
    var rangePosition: (low: Double, high: Double, dot: Double)? {
        guard let value, let usualLow, let usualHigh,
              value.isFinite, usualLow.isFinite, usualHigh.isFinite, usualHigh >= usualLow else { return nil }
        let span = max(usualHigh - usualLow, max(abs(usualHigh), 1) * 0.02)
        let start = usualLow - span / 2, end = usualHigh + span / 2
        let position = { (v: Double) in min(1, max(0, (v - start) / (end - start))) }
        return (position(usualLow), position(usualHigh), position(value))
    }
}

/// A card of "what to look at": a fact and the personal norm. It never
/// carries advice; the only action of the screen is the verdict's.
struct TodayFinding: Decodable, Sendable, Equatable, Identifiable {
    var id: String { key }
    let key: String
    /// signal, combined, multiday, trend_positive, or a future value.
    let kind: String
    let direction: String?
    /// new, repeat, chronic, or a future value.
    let novelty: String
    let rank: Int?
    let safety: Bool
    let text: String
    let detail: String?
    let explanationKey: String?
    let destination: TodayInsightDestination?

    enum CodingKeys: String, CodingKey {
        case key, kind, direction, novelty, rank, safety, text, detail, destination
        case explanationKey = "explanation_key"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        // A card without its fact line has nothing to show; drop it.
        text = try c.decode(String.self, forKey: .text)
        kind = (try? c.decode(String.self, forKey: .kind)) ?? "unknown"
        direction = (try? c.decodeIfPresent(String.self, forKey: .direction)) ?? nil
        novelty = (try? c.decode(String.self, forKey: .novelty)) ?? "unknown"
        rank = (try? c.decodeIfPresent(Int.self, forKey: .rank)) ?? nil
        safety = (try? c.decodeIfPresent(Bool.self, forKey: .safety)) ?? false
        let detail = (try? c.decodeIfPresent(String.self, forKey: .detail)) ?? nil
        self.detail = detail?.isEmpty == false ? detail : nil
        explanationKey = ExplanationKey.normalized((try? c.decodeIfPresent(String.self, forKey: .explanationKey)) ?? nil)
        destination = (try? c.decodeIfPresent(TodayInsightDestination.self, forKey: .destination)) ?? nil
    }

    var isPositive: Bool { kind == "trend_positive" }

    var resolvedDestination: InsightDestination { InsightDestination.resolve(destination) }
}

/// The evening sleep landmark, present only from the profile's evening.
struct TodayEvening: Decodable, Sendable, Equatable {
    let wake: String?
    let bedtime: String?
    let text: String

    enum CodingKeys: String, CodingKey { case wake, bedtime, text }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        wake = (try? c.decodeIfPresent(String.self, forKey: .wake)) ?? nil
        bedtime = (try? c.decodeIfPresent(String.self, forKey: .bedtime)) ?? nil
    }
}

// MARK: - Readiness history

struct ReadinessPoint: Decodable, Sendable, Identifiable, Hashable {
    var id: String { date }
    let date: String
    let score: Int
}

/// Score change across the returned readiness window (health_dashboard #338):
/// last point minus first point, computed by the server.
struct ReadinessChange: Decodable, Sendable, Hashable {
    let fromDate: String?
    let toDate: String?
    let fromScore: Int?
    let toScore: Int?
    let delta: Int

    enum CodingKeys: String, CodingKey {
        case delta
        case fromDate = "from_date"
        case toDate = "to_date"
        case fromScore = "from_score"
        case toScore = "to_score"
    }
}

// MARK: - Sleep nights (/api/sleep/nights)

/// One wake date of the server's per-night sleep series. Hours follow the
/// sleep_* metric convention; `efficiency` is the server's percent verdict and
/// is absent when the night is not eligible. The app never derives it.
struct SleepNight: Decodable, Sendable, Identifiable, Hashable {
    var id: String { date }
    let date: String
    var asleepHours: Double? = nil
    var awakeHours: Double? = nil
    var deepHours: Double? = nil
    var remHours: Double? = nil
    var coreHours: Double? = nil
    /// Coarse asleep time from sources without per-stage tracking (RingConn,
    /// iPhone Sleep Schedule, older Apple Watch).
    var unspecifiedHours: Double? = nil
    var efficiency: Double? = nil
    var efficiencyEligible: Bool? = nil
    var efficiencyReason: String? = nil
    /// Server verdict on whether per-stage tracking exists for the night.
    /// nil = the server did not say; the app asserts nothing then.
    var stagesMeasured: Bool? = nil
    /// Device the server selected for the night, shown verbatim; nil hides it.
    var source: String? = nil

    enum CodingKeys: String, CodingKey {
        case date, efficiency, source
        case stagesMeasured = "stages_measured"
        case asleepHours = "asleep_hours"
        case awakeHours = "awake_hours"
        case deepHours = "deep_hours"
        case remHours = "rem_hours"
        case coreHours = "core_hours"
        case unspecifiedHours = "unspecified_hours"
        case efficiencyEligible = "efficiency_eligible"
        case efficiencyReason = "efficiency_reason"
    }
}

struct SleepNightsResponse: Decodable, Sendable {
    let from: String?
    let to: String?
    let nights: [SleepNight]
}

// MARK: - Lean dashboard (cards-only)

struct DashboardResponse: Decodable, Sendable {
    let date: String
    let lastUpdated: String?
    let cards: [CardData]?

    enum CodingKeys: String, CodingKey {
        case date, cards
        case lastUpdated = "last_updated"
    }
}

struct CardData: Decodable, Sendable, Identifiable {
    var id: String { metric }
    let metric: String
    let value: Double
    let prev: Double?
    let unit: String
    let date: String
}

// MARK: - Latest values

struct LatestValue: Decodable, Sendable, Identifiable, Hashable {
    var id: String { metric }
    let metric: String
    let value: Double
    let unit: String
    let date: String
}

// MARK: - Metric list / data / range

struct MetricSummary: Decodable, Sendable, Identifiable, Hashable {
    var id: String { name }
    let name: String
    /// Localized human-readable name from the server (depends on `?lang=`).
    /// Falls back to `name` when the server doesn't ship a translation
    /// (legacy server pre-`display_name`).
    let displayName: String?
    let units: String
    let count: Int
    let min: String
    let max: String
    let unitStatus: String?
    let variantLabel: String?
    /// Server display bounds for the value axis (health_dashboard #350);
    /// nil when the server leaves the scale to the client.
    var axisMin: Double? = nil
    var axisMax: Double? = nil
    /// Catalog fields for plain-language copy; all optional on older servers.
    var shortName: String? = nil
    var plain: String? = nil
    var goodWhen: String? = nil
    /// `lower_better | higher_better | target_band | neutral`.
    var goodDirection: String? = nil
    var unitLabel: String? = nil

    var unitMetadata: MetricUnitMetadata {
        MetricUnitMetadata(metric: name, units: units, status: unitStatus, label: unitLabel)
    }

    var title: String { displayName.flatMap { $0.isEmpty ? nil : $0 } ?? name }

    func variantDescription(hasNameCollision: Bool) -> String? {
        if let variantLabel, !variantLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return variantLabel
        }
        return hasNameCollision ? String(localized: "Identifier: \(name)") : nil
    }

    /// Server shipped two shapes in the wild:
    ///  - new: `name`, `units`, `count`, `min`, `max`, `display_name`
    ///  - legacy: `Name`, `Units`, `Count`, `Min`, `Max` (Go default JSON)
    /// Decode both so the iOS app keeps working before the server ships
    /// the new endpoint.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        func str(_ keys: String...) throws -> String {
            for k in keys {
                if let v = try? c.decode(String.self, forKey: AnyKey(k)) { return v }
            }
            throw DecodingError.keyNotFound(
                AnyKey(keys.first ?? ""),
                .init(codingPath: c.codingPath,
                      debugDescription: "none of \(keys) present")
            )
        }
        func int(_ keys: String...) throws -> Int {
            for k in keys {
                if let v = try? c.decode(Int.self, forKey: AnyKey(k)) { return v }
            }
            throw DecodingError.keyNotFound(
                AnyKey(keys.first ?? ""),
                .init(codingPath: c.codingPath,
                      debugDescription: "none of \(keys) present")
            )
        }
        self.name  = try str("name", "Name")
        self.units = try str("units", "Units")
        self.count = try int("count", "Count")
        self.min   = try str("min", "Min")
        self.max   = try str("max", "Max")
        self.displayName = try? c.decode(String.self, forKey: AnyKey("display_name"))
        let statusKey = AnyKey("unit_status")
        self.unitStatus = c.contains(statusKey) ? ((try? c.decode(String.self, forKey: statusKey)) ?? "unknown") : nil
        self.variantLabel = try? c.decode(String.self, forKey: AnyKey("variant_label"))
        self.axisMin = try? c.decode(Double.self, forKey: AnyKey("axis_min"))
        self.axisMax = try? c.decode(Double.self, forKey: AnyKey("axis_max"))
        self.shortName = try? c.decode(String.self, forKey: AnyKey("short_name"))
        self.plain = try? c.decode(String.self, forKey: AnyKey("plain"))
        self.goodWhen = try? c.decode(String.self, forKey: AnyKey("good_when"))
        self.goodDirection = try? c.decode(String.self, forKey: AnyKey("good_direction"))
        self.unitLabel = try? c.decode(String.self, forKey: AnyKey("unit_label"))
    }

    private struct AnyKey: CodingKey, Hashable {
        let stringValue: String
        init(_ s: String) { self.stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { nil }
    }
}

struct MetricDataResponse: Decodable, Sendable {
    let metric: String
    let bucket: String
    let agg: String
    let points: [DataPoint]?
    let bySource: Bool?
    let pointsBySource: [SourceDataPoints]?
    /// Server-computed last/avg/min/max over `points` (health_dashboard #338).
    /// Absent on older servers, for by-source responses and for empty ranges.
    var summary: MetricDataSummary? = nil
    /// Resolved window echoed for `days=N` and explicit ranges (#350).
    var from: String? = nil
    var to: String? = nil
    /// Server display bounds for the value axis (#350).
    var axisMin: Double? = nil
    var axisMax: Double? = nil

    enum CodingKeys: String, CodingKey {
        case metric, bucket, agg, points, summary, from, to
        case bySource = "by_source"
        case pointsBySource = "points_by_source"
        case axisMin = "axis_min"
        case axisMax = "axis_max"
    }

    /// The echoed window, when the server sent a valid one.
    var window: MetricDateWindow? {
        guard let from, let to else { return nil }
        return MetricDateWindow(from: from, to: to)
    }
}

/// `summary` of `/api/metrics/data`. Every value is the server's; the app only
/// formats it. Fields stay optional so a partial object still decodes.
struct MetricDataSummary: Decodable, Sendable, Hashable {
    var last: Double?
    var avg: Double?
    var min: Double?
    var max: Double?
    var points: Int?
    var aggregation: String?
    var rule: String?
}

struct DataPoint: Decodable, Sendable, Hashable {
    let date: String
    let qty: Double
    let min: Double?
    let max: Double?
}

struct SourceDataPoints: Decodable, Sendable, Identifiable {
    var id: String { source }
    let source: String
    let points: [DataPoint]
}

struct MetricDateRange: Decodable, Sendable {
    let min: String
    let max: String
}

// MARK: - Section detail (/api/section/{key})

struct SectionResponse: Decodable, Sendable {
    var workouts: WorkoutFeed? = nil
    let key: String
    let title: String
    let summary: String
    let details: [SectionDetail]
    let charts: [SectionChart]
    let explains: [SectionExplain]
}

struct SectionDetail: Decodable, Sendable, Hashable {
    let label: String
    let value: String
    let trend: String?
    let note: String?
    /// Day the value belongs to (server PR #371); nil on older servers.
    var asOfRaw: Lenient<String>? = nil
    var asOf: String? { LatestDating.day(asOfRaw?.value) }

    enum CodingKeys: String, CodingKey {
        case label, value, trend, note
        case asOfRaw = "as_of"
    }
}

struct SectionChart: Decodable, Sendable, Hashable {
    let metric: String?
    let agg: String?
    let label: String
    let unit: String?
    /// Legacy light-theme hex; mapped to a DS token, never drawn as sRGB.
    let color: String?
    /// Semantic colour token (`heart`, `sleep`, …) when the server sends one.
    var colorToken: String? = nil
    let type: String?
    let stacked: Bool?
    let virtual: Bool?

    enum CodingKeys: String, CodingKey {
        case metric, agg, label, unit, color, type, stacked, virtual
        case colorToken = "color_token"
    }

    /// The values for `charts`. A chart that only changed its look (label,
    /// colour) keeps the ones already shown until new ones arrive; values of
    /// charts that are gone are dropped.
    static func carry<Value>(_ values: [SectionChart: Value], to charts: [SectionChart]) -> [SectionChart: Value] {
        var result: [SectionChart: Value] = [:]
        for chart in charts where chart.metric != nil {
            result[chart] = values[chart] ?? values.first {
                $0.key.metric == chart.metric && $0.key.agg == chart.agg && $0.key.unit == chart.unit
            }?.value
        }
        return result
    }
}

struct SectionExplain: Decodable, Sendable, Hashable {
    let title: String
    let body: String
}

// MARK: - Section catalogue

/// Catalogue of detail-page sections returned by `GET /api/sections?lang=`
/// (`health_dashboard` PR #90). Drives the Trends tab's row list — added
/// to replace the previous hardcoded three-row block whose titles and
/// subtitles never localized. New section keys appearing on the server
/// auto-surface in Trends without an App Store release.
struct SectionsCatalogueResponse: Decodable, Sendable {
    let sections: [SectionCatalogueEntry]
}

struct SectionCatalogueEntry: Decodable, Sendable, Identifiable, Hashable {
    var id: String { key }
    /// Stable routing identifier — matches `/api/section/{key}` path,
    /// used to navigate into `SectionDetailView`.
    let key: String
    /// Server-localized title (`section_<key>_title` i18n key).
    let title: String
    /// Server-localized subtitle (`section_<key>_subtitle` i18n key).
    let subtitle: String
    /// Abstract token: `heart` / `activity` / `leaf` / future values.
    /// iOS maps to SF Symbol + DS tint client-side because both are
    /// design semantics, not translations. Unknown values fall back
    /// to a generic glyph so a server-added section still renders.
    let icon: String
}

// MARK: - User / tenant settings

/// Server returns a heavy payload that mostly belongs to the web (reports).
/// We only decode the fields the mobile app actually shows.
/// `username` / `tenant` / `isAdmin` are optional — older servers (pre PR #18)
/// don't ship them; the iOS Account block degrades to "unknown" gracefully.
struct UserSettings: Decodable, Sendable {
    let timezone: String?
    let reportLang: String?
    let username: String?
    let tenant: String?
    let isAdmin: Bool?
    /// Sent only for a device key: the id push registration must use.
    var deviceID: String? = nil

    enum CodingKeys: String, CodingKey {
        case timezone, username, tenant
        case reportLang = "report_lang"
        case isAdmin = "is_admin"
        case deviceID = "device_id"
    }
}

// MARK: - Independent AI opinions and daily energy history

struct TodayAIInsight: Decodable, Sendable {
    let partialEvidence: Bool?
    let stale: Bool?
    let sourceDate: String?
    let generatedAt: String?
    let text: String
    let stance: String
    let alternativeAction: String?
    let factIDs: [String]?
    let evidenceIDs: [String]?
    enum CodingKeys: String, CodingKey {
        case stale
        case partialEvidence = "partial_evidence"
        case sourceDate = "source_date"
        case generatedAt = "generated_at"
        case text, stance
        case alternativeAction = "alternative_action"
        case factIDs = "fact_ids"
        case evidenceIDs = "evidence_ids"
    }
}

struct TodayInsightSlot: Decodable, Sendable {
    let key: String
    let state: String
    let freshForSnapshot: Bool
    let retryAfterSeconds: Int?
    enum CodingKeys: String, CodingKey {
        case key, state
        case freshForSnapshot = "fresh_for_snapshot"
        case retryAfterSeconds = "retry_after_seconds"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = (try? container.decode(String.self, forKey: .key)) ?? ""
        state = (try? container.decode(String.self, forKey: .state)) ?? "unknown"
        freshForSnapshot = (try? container.decode(Bool.self, forKey: .freshForSnapshot)) ?? false
        retryAfterSeconds = try? container.decode(Int.self, forKey: .retryAfterSeconds)
    }
}

extension TodayInsightsResponse {
    func domain(_ key: String) -> TodayInsightDomain? { domains.first { $0.key == key } }

    func visibleAI(for key: String) -> TodayAIInsight? {
        if generation.narrativeMode == "disabled" { return nil }
        let candidate = key == "overall" ? aiInsight : domain(key)?.aiInsight
        if candidate?.stale == true { return candidate }
        if let slots = generation.slots {
            guard let slot = slots.first(where: { $0.key == key }),
                  slot.state == "ready", slot.freshForSnapshot else { return nil }
        } else {
            guard generation.state == "ready", generation.freshForSnapshot else { return nil }
        }
        return key == "overall" ? aiInsight : domain(key)?.aiInsight
    }

    func state(for key: String) -> String {
        if let slots = generation.slots { return slots.first(where: { $0.key == key })?.state ?? "unknown" }
        return generation.state
    }
}

enum InsightDestination: Equatable {
    case sleep, energy, section(String), none
    static func resolve(domain: TodayInsightDomain) -> Self {
        switch domain.key {
        case "sleep": return .sleep
        case "energy": return .energy
        case "recovery": return .section("recovery")
        default:
            if domain.destination.kind == "section", !domain.destination.id.isEmpty {
                return .section(domain.destination.id)
            }
            return .none
        }
    }

    /// A finding's destination as sent by the server; unknown kinds and
    /// empty ids are not navigable.
    static func resolve(_ destination: TodayInsightDestination?) -> Self {
        guard let destination else { return .none }
        switch destination.kind {
        case "sleep": return .sleep
        case "energy": return .energy
        case "section": return destination.id.isEmpty ? .none : .section(destination.id)
        default: return .none
        }
    }
}

struct EnergyHistoryResponse: Decodable, Sendable {
    let granularity: String
    let points: [EnergyHistoryPoint]
    /// Effective day limit and the first/last returned date (#350); absent
    /// on older servers, and `from`/`to` are absent without points.
    let days: Int?
    let from: String?
    let to: String?
    enum CodingKeys: String, CodingKey { case granularity, points, days, from, to }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        granularity = try c.decode(String.self, forKey: .granularity)
        guard granularity == "day" else {
            throw DecodingError.dataCorruptedError(forKey: .granularity, in: c, debugDescription: "Expected daily energy history")
        }
        points = try c.decodeIfPresent([EnergyHistoryPoint].self, forKey: .points) ?? []
        days = (try? c.decodeIfPresent(Int.self, forKey: .days)) ?? nil
        from = (try? c.decodeIfPresent(String.self, forKey: .from)) ?? nil
        to = (try? c.decodeIfPresent(String.self, forKey: .to)) ?? nil
    }
}

struct EnergyHistoryPoint: Decodable, Sendable, Identifiable {
    var id: String { date }
    let date: String
    let capacity: Int
    let currentEOD: Int
    let drain: Int
    let verdict: String
    enum CodingKeys: String, CodingKey {
        case date, capacity, drain, verdict
        case currentEOD = "current_eod"
    }
}

// MARK: - Lenient array decoding

extension KeyedDecodingContainer {
    /// The server's OpenAPI marks several lists nullable (Go nil slices
    /// encode as `null`). A missing key or `null` decodes as an empty list;
    /// a present but malformed list still throws.
    func decodeLenientArray<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> [T] {
        try decodeIfPresent([T].self, forKey: key) ?? []
    }
}

// Declared in extensions so the memberwise initialisers stay available.
extension TodayInsight {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = try c.decode(String.self, forKey: .state)
        title = try c.decode(String.self, forKey: .title)
        observation = try c.decode(String.self, forKey: .observation)
        // An updating status has an observation but no interpretation yet.
        meaning = state == "updating" ? try c.decodeIfPresent(String.self, forKey: .meaning) ?? ""
                                      : try c.decode(String.self, forKey: .meaning)
        nextStep = try c.decodeIfPresent(TodayInsightAction.self, forKey: .nextStep)
        evidenceIDs = try c.decodeLenientArray(String.self, forKey: .evidenceIDs)
        fallback = try c.decode(Bool.self, forKey: .fallback)
    }
}

extension TodayInsightChange {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        domain = try c.decode(String.self, forKey: .domain)
        severity = try c.decode(String.self, forKey: .severity)
        title = try c.decode(String.self, forKey: .title)
        detail = try c.decode(String.self, forKey: .detail)
        evidenceIDs = try c.decodeLenientArray(String.self, forKey: .evidenceIDs)
        destination = try c.decode(TodayInsightDestination.self, forKey: .destination)
    }
}

extension SourceDataPoints {
    enum CodingKeys: String, CodingKey { case source, points }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decode(String.self, forKey: .source)
        points = try c.decodeLenientArray(DataPoint.self, forKey: .points)
    }
}

extension SectionResponse {
    enum CodingKeys: String, CodingKey { case key, title, summary, details, charts, explains }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        title = try c.decode(String.self, forKey: .title)
        summary = try c.decode(String.self, forKey: .summary)
        details = try c.decodeLenientArray(SectionDetail.self, forKey: .details)
        charts = try c.decodeLenientArray(SectionChart.self, forKey: .charts)
        explains = try c.decodeLenientArray(SectionExplain.self, forKey: .explains)
    }
}

/// `/api/readiness-history` wrapper; `points: null` decodes as an empty list.
struct ReadinessHistoryResponse: Decodable, Sendable {
    let points: [ReadinessPoint]
    /// Server-computed change across `points`; absent below two points and on
    /// servers older than health_dashboard #338.
    var change: ReadinessChange? = nil

    enum CodingKeys: String, CodingKey { case points, change }

    init(points: [ReadinessPoint], change: ReadinessChange? = nil) {
        self.points = points
        self.change = change
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        points = try c.decodeLenientArray(ReadinessPoint.self, forKey: .points)
        change = try? c.decodeIfPresent(ReadinessChange.self, forKey: .change)
    }
}

extension MetricDataResponse {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        metric = try c.decode(String.self, forKey: .metric)
        bucket = try c.decode(String.self, forKey: .bucket)
        agg = try c.decode(String.self, forKey: .agg)
        points = try c.decodeIfPresent([DataPoint].self, forKey: .points)
        bySource = try c.decodeIfPresent(Bool.self, forKey: .bySource)
        pointsBySource = try c.decodeIfPresent([SourceDataPoints].self, forKey: .pointsBySource)
        // An additive field must never break the chart it describes.
        summary = try? c.decodeIfPresent(MetricDataSummary.self, forKey: .summary)
        from = try? c.decodeIfPresent(String.self, forKey: .from)
        to = try? c.decodeIfPresent(String.self, forKey: .to)
        axisMin = try? c.decodeIfPresent(Double.self, forKey: .axisMin)
        axisMax = try? c.decodeIfPresent(Double.self, forKey: .axisMax)
    }
}

extension MetricDataSummary {
    enum CodingKeys: String, CodingKey { case last, avg, min, max, points, aggregation, rule }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        last = try? c.decodeIfPresent(Double.self, forKey: .last)
        avg = try? c.decodeIfPresent(Double.self, forKey: .avg)
        min = try? c.decodeIfPresent(Double.self, forKey: .min)
        max = try? c.decodeIfPresent(Double.self, forKey: .max)
        points = try? c.decodeIfPresent(Int.self, forKey: .points)
        aggregation = try? c.decodeIfPresent(String.self, forKey: .aggregation)
        rule = try? c.decodeIfPresent(String.self, forKey: .rule)
    }
}

extension SleepNight {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(String.self, forKey: .date)
        asleepHours = try? c.decodeIfPresent(Double.self, forKey: .asleepHours)
        awakeHours = try? c.decodeIfPresent(Double.self, forKey: .awakeHours)
        deepHours = try? c.decodeIfPresent(Double.self, forKey: .deepHours)
        remHours = try? c.decodeIfPresent(Double.self, forKey: .remHours)
        coreHours = try? c.decodeIfPresent(Double.self, forKey: .coreHours)
        unspecifiedHours = try? c.decodeIfPresent(Double.self, forKey: .unspecifiedHours)
        efficiency = try? c.decodeIfPresent(Double.self, forKey: .efficiency)
        efficiencyEligible = try? c.decodeIfPresent(Bool.self, forKey: .efficiencyEligible)
        efficiencyReason = try? c.decodeIfPresent(String.self, forKey: .efficiencyReason)
        stagesMeasured = try? c.decodeIfPresent(Bool.self, forKey: .stagesMeasured)
        source = try? c.decodeIfPresent(String.self, forKey: .source)
    }
}

extension SleepNightsResponse {
    enum CodingKeys: String, CodingKey { case from, to, nights }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        from = try? c.decodeIfPresent(String.self, forKey: .from)
        to = try? c.decodeIfPresent(String.self, forKey: .to)
        nights = try c.decodeLenientArray(SleepNight.self, forKey: .nights)
    }
}
