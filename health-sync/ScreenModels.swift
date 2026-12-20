import Foundation

// Server-driven screen (`GET /api/screens/{key}`, catalog v1). The server
// computes and words everything; the client only lays blocks out. Decoding is
// lenient: every block is decoded on its own, and a block that is unknown or
// misses a required field becomes `.unsupported` without failing the response.

// MARK: - Open strings, normalized

nonisolated enum ScreenState: Sendable, Equatable {
    case ready, preliminary
    init(raw: String?) { self = raw == "preliminary" ? .preliminary : .ready }
}

nonisolated enum ScreenTone: Sendable, Equatable {
    case positive, negative, neutral, warning, info
    init(raw: String?) {
        switch raw {
        case "positive": self = .positive
        case "negative": self = .negative
        case "warning": self = .warning
        case "info": self = .info
        default: self = .neutral
        }
    }
}

nonisolated enum ScreenUnit: Sendable, Equatable {
    case hours, minutes, percent, score, bpm, ms, count, kcal, steps, km, celsius, number, unknown
    init(raw: String?) {
        switch raw {
        case "hours": self = .hours
        case "minutes": self = .minutes
        case "percent": self = .percent
        case "score": self = .score
        case "bpm": self = .bpm
        case "ms": self = .ms
        case "count": self = .count
        case "kcal": self = .kcal
        case "steps": self = .steps
        case "km": self = .km
        case "celsius": self = .celsius
        case "number": self = .number
        default: self = .unknown
        }
    }
}

/// `up`, `down` or `flat`; anything else is no trend.
nonisolated enum ScreenTrend: String, Sendable, Equatable {
    case up, down, flat
}

nonisolated enum ScreenStage: Sendable, Equatable {
    case deep, core, rem, unspecified, awake, other
    init(raw: String) {
        switch raw {
        case "deep": self = .deep
        case "core": self = .core
        case "rem": self = .rem
        case "unspecified": self = .unspecified
        case "awake": self = .awake
        default: self = .other
        }
    }
}

/// Closed client icon list. Unknown keys render no icon.
nonisolated enum ScreenIcon: String, Sendable, Equatable {
    case moon, wake, gauge, watch, ring, phone
    // Catalog v2.
    case heart, activity, leaf, energy, thermometer, lungs, bolt, walk, waveform, drop, bed, safety
    case trendUp = "trend_up"
    case calendar, stack
}

/// The only v1 action: open an explanation. Anything else is dropped.
nonisolated struct ScreenAction: Sendable, Equatable {
    let key: String
    let date: String
    let label: String
}

// MARK: - Navigation (catalog v2)

/// A normal range in chart units.
nonisolated struct ScreenBand: Sendable, Equatable, Hashable {
    let low: Double
    let high: Double
}

/// The context a metric detail shows in monitor mode.
nonisolated struct ScreenMonitor: Sendable, Equatable, Hashable {
    let key: String
    let title: String?
    let valueText: String?
    let stateText: String?
    let rangeText: String?
    let asOf: String?
    let explanationKey: String?
    let explanationDate: String?
    /// In chart units; never present for `wrist_temp`.
    let band: ScreenBand?
}

/// Closed client-side tables mirroring the backend `ScreenNavigationTargets`
/// and `ScreenMonitorMetrics`. A navigation outside them is dropped.
nonisolated enum ScreenNavigationTargets {
    struct Target: Sendable {
        let params: [String: [String]]
        let required: [String]
    }

    static let screens: [String: Target] = [
        "sleep": Target(params: [:], required: []),
        "today": Target(params: [:], required: []),
        "trends": Target(params: ["days": ["7", "30", "90"]], required: []),
        "energy": Target(params: ["days": ["7", "14", "30"]], required: []),
        "section": Target(params: ["section": ["cardio", "activity", "recovery", "sleep"], "days": ["7", "30", "90"]],
                          required: ["section"]),
    ]

    /// Monitor series key to the metric its `open_metric` opens.
    static let monitorMetrics: [String: String] = [
        "resting_hr": "resting_heart_rate",
        "hrv": "heart_rate_variability",
        "respiratory_rate": "respiratory_rate",
        "wrist_temp": "wrist_temperature",
        "spo2": "blood_oxygen_saturation",
    ]

    static func isValid(screen: String, params: [String: String]) -> Bool {
        guard let target = screens[screen] else { return false }
        for (name, value) in params {
            guard let allowed = target.params[name], allowed.contains(value) else { return false }
        }
        return target.required.allSatisfy { !(params[$0] ?? "").isEmpty }
    }
}

/// A tap target that opens another screen or a metric. Separate from
/// `ScreenAction`, which stays `open_explanation` only; an element may carry both.
nonisolated struct ScreenNavigation: Sendable, Equatable {
    enum Target: Sendable, Equatable {
        case screen(key: String, params: [String: String])
        case metric(key: String, monitor: ScreenMonitor?)
    }

    let label: String
    let target: Target
}

// MARK: - Block payloads

nonisolated struct ScreenBlockCommon: Sendable, Equatable {
    let id: String
    let title: String?
    let asOf: String?
    let state: ScreenState
    let action: ScreenAction?
    /// Catalog v2: tap target of the whole block.
    let navigation: ScreenNavigation?

    init(id: String, title: String?, asOf: String?, state: ScreenState, action: ScreenAction?,
         navigation: ScreenNavigation? = nil) {
        self.id = id
        self.title = title
        self.asOf = asOf
        self.state = state
        self.action = action
        self.navigation = navigation
    }
}

nonisolated struct ScreenRingBlock: Sendable, Equatable {
    let common: ScreenBlockCommon
    let valueText: String
    let caption: String
    /// 0...1; nil draws no arc.
    let fraction: Double?
    let tone: ScreenTone
    let accessibilityLabel: String?
}

nonisolated struct ScreenValueCard: Sendable, Equatable {
    let title: String
    let valueText: String
    let icon: ScreenIcon?
    let subtitle: String?
    let asOf: String?
    let state: ScreenState
    // Catalog v2 additions.
    let tone: ScreenTone?
    let trend: ScreenTrend?
    let navigation: ScreenNavigation?
    let action: ScreenAction?

    init(title: String, valueText: String, icon: ScreenIcon?, subtitle: String?, asOf: String?, state: ScreenState,
         tone: ScreenTone? = nil, trend: ScreenTrend? = nil, navigation: ScreenNavigation? = nil, action: ScreenAction? = nil) {
        self.title = title
        self.valueText = valueText
        self.icon = icon
        self.subtitle = subtitle
        self.asOf = asOf
        self.state = state
        self.tone = tone
        self.trend = trend
        self.navigation = navigation
        self.action = action
    }
}

nonisolated struct ScreenValueCardsBlock: Sendable, Equatable {
    let common: ScreenBlockCommon
    let items: [ScreenValueCard]
}

nonisolated struct ScreenSegment: Sendable, Equatable {
    /// Raw server stage id.
    let stage: String
    let kind: ScreenStage
    let label: String
    /// Minutes, only for proportions.
    let value: Double
    let valueText: String
}

nonisolated struct ScreenBreakdownBlock: Sendable, Equatable {
    let common: ScreenBlockCommon
    let segments: [ScreenSegment]
    let note: String?
}

nonisolated struct ScreenChartSeries: Sendable, Equatable {
    let stage: String
    let kind: ScreenStage
    let label: String
}

nonisolated struct ScreenStackedPoint: Sendable, Equatable {
    let date: String
    /// A missing stage key is a gap, never zero.
    let values: [String: Double]
    let text: String?
}

nonisolated struct ScreenChartStackedBlock: Sendable, Equatable {
    let common: ScreenBlockCommon
    let unit: ScreenUnit
    /// Stack order.
    let series: [ScreenChartSeries]
    let points: [ScreenStackedPoint]
    let caption: String?
    let accessibilityLabel: String?
}

nonisolated struct ScreenListRow: Sendable, Equatable {
    let title: String
    let valueText: String?
    let subtitle: String?
    let icon: ScreenIcon?
    let asOf: String?
    // Catalog v2 additions.
    let tone: ScreenTone?
    let navigation: ScreenNavigation?
    let action: ScreenAction?

    init(title: String, valueText: String?, subtitle: String?, icon: ScreenIcon?, asOf: String?,
         tone: ScreenTone? = nil, navigation: ScreenNavigation? = nil, action: ScreenAction? = nil) {
        self.title = title
        self.valueText = valueText
        self.subtitle = subtitle
        self.icon = icon
        self.asOf = asOf
        self.tone = tone
        self.navigation = navigation
        self.action = action
    }
}

nonisolated struct ScreenListBlock: Sendable, Equatable {
    let common: ScreenBlockCommon
    let rows: [ScreenListRow]
    let collapsed: Bool
}

nonisolated struct ScreenInsightSlotBlock: Sendable, Equatable {
    let common: ScreenBlockCommon
    /// sleep, recovery or energy.
    let slot: String
}

// MARK: Catalog v2 payloads

nonisolated struct ScreenBadge: Sendable, Equatable {
    let text: String
    let tone: ScreenTone
}

nonisolated struct ScreenRingItem: Sendable, Equatable {
    let id: String
    let title: String
    let valueText: String
    /// 0...1; nil draws no arc.
    let fraction: Double?
    let caption: String?
    let tone: ScreenTone
    let asOf: String?
    let navigation: ScreenNavigation?
    let action: ScreenAction?
}

/// One to three rings; also allowed as hero.
nonisolated struct ScreenRingRowBlock: Sendable, Equatable {
    let common: ScreenBlockCommon
    let items: [ScreenRingItem]
}

nonisolated struct ScreenValueSeries: Sendable, Equatable {
    let id: String
    let label: String
    /// Design-system token key; unknown tokens render neutral.
    let colorToken: String?
}

nonisolated struct ScreenValuePoint: Sendable, Equatable {
    let date: String
    /// A missing series key is a gap, never zero.
    let values: [String: Double]
    let text: String?
}

nonisolated struct ScreenAxis: Sendable, Equatable {
    let min: Double?
    let max: Double?
}

/// Payload of `chart_line` and `chart_bar`.
nonisolated struct ScreenValueChartBlock: Sendable, Equatable {
    let common: ScreenBlockCommon
    let unit: ScreenUnit
    let series: [ScreenValueSeries]
    let points: [ScreenValuePoint]
    let area: Bool
    /// `chart_bar` only: the series stack.
    let stacked: Bool
    let axis: ScreenAxis?
    let band: ScreenBand?
    let caption: String?
    let accessibilityLabel: String?
    /// A sparkline without axes.
    let compact: Bool
    var unambiguousPoints = true
    /// Catalog v10: server-worded day coverage of the range ("6 из 7 дн.").
    var coverageText: String? = nil
}

nonisolated struct ScreenTextBlock: Sendable, Equatable {
    let common: ScreenBlockCommon
    let title: String?
    let paragraphs: [String]
}

nonisolated struct ScreenStatBlock: Sendable, Equatable {
    let common: ScreenBlockCommon
    let valueText: String
    let label: String
    let caption: String?
    let badge: ScreenBadge?
    let asOf: String?
}

nonisolated struct ScreenCalloutBlock: Sendable, Equatable {
    let common: ScreenBlockCommon
    let title: String
    let body: String?
    let badge: ScreenBadge?
    let lines: [String]
    let tone: ScreenTone?
    let note: String?
    let navigation: ScreenNavigation?
    let action: ScreenAction?
}

/// Tile geometry: where `value` sits between `low` and `high`.
nonisolated struct ScreenTileRange: Sendable, Equatable {
    let low: Double
    let high: Double
    let value: Double
}

nonisolated struct ScreenTile: Sendable, Equatable {
    let id: String
    let title: String
    let valueText: String
    let icon: ScreenIcon?
    let stateText: String?
    let tone: ScreenTone?
    let range: ScreenTileRange?
    let rangeText: String?
    let note: String?
    let asOf: String?
    let navigation: ScreenNavigation?
    let action: ScreenAction?
}

nonisolated struct ScreenTileGridBlock: Sendable, Equatable {
    let common: ScreenBlockCommon
    let tiles: [ScreenTile]
}

/// Catalog v10 comparison status. Unknown values fall back to `.stable`
/// (neutral); the wording is always the server's `status_text`.
nonisolated enum ScreenComparisonStatus: String, Sendable, Equatable {
    case better, worse, up, down, stable, insufficient
    init(raw: String?) { self = raw.flatMap(Self.init(rawValue:)) ?? .stable }
}

nonisolated struct ScreenComparisonRow: Sendable, Equatable {
    let id: String
    let label: String
    let valueText: String?
    let baselineText: String?
    let changeText: String?
    /// Optional captions ("Now", "Before", "Change"); nil on older payloads.
    var valueLabel: String? = nil
    var baselineLabel: String? = nil
    var changeLabel: String? = nil
    let status: ScreenComparisonStatus
    let statusText: String
    /// False for a status this version does not know; it is shown neutrally as `.stable`.
    var statusKnown = true
    let tone: ScreenTone
    let trend: ScreenTrend?
    let days: Int?
    let daysWithData: Int?
    let previousDaysWithData: Int?
    let coverageText: String?
    let navigation: ScreenNavigation?
}

nonisolated struct ScreenComparisonBlock: Sendable, Equatable {
    let common: ScreenBlockCommon
    let from: String?
    let to: String?
    let previousFrom: String?
    let previousTo: String?
    let periodText: String
    let note: String?
    let rows: [ScreenComparisonRow]
}

nonisolated enum ScreenBlock: Sendable, Equatable, Identifiable {
    case ring(ScreenRingBlock)
    case valueCards(ScreenValueCardsBlock)
    case breakdown(ScreenBreakdownBlock)
    case chartStacked(ScreenChartStackedBlock)
    case list(ScreenListBlock)
    case insightSlot(ScreenInsightSlotBlock)
    // Catalog v2.
    case ringRow(ScreenRingRowBlock)
    case chartLine(ScreenValueChartBlock)
    case chartBar(ScreenValueChartBlock)
    case metricSeries(ScreenBlockCommon, MetricSeries)
    case text(ScreenTextBlock)
    case stat(ScreenStatBlock)
    case callout(ScreenCalloutBlock)
    case tileGrid(ScreenTileGridBlock)
    case comparison(ScreenComparisonBlock)
    case unsupported(id: String, type: String)

    var id: String {
        switch self {
        case .ring(let b): b.common.id
        case .valueCards(let b): b.common.id
        case .breakdown(let b): b.common.id
        case .chartStacked(let b): b.common.id
        case .list(let b): b.common.id
        case .insightSlot(let b): b.common.id
        case .ringRow(let b): b.common.id
        case .chartLine(let b), .chartBar(let b): b.common.id
        case .metricSeries(let common, _): common.id
        case .text(let b): b.common.id
        case .stat(let b): b.common.id
        case .callout(let b): b.common.id
        case .tileGrid(let b): b.common.id
        case .comparison(let b): b.common.id
        case .unsupported(let id, _): id
        }
    }

    var isRenderable: Bool {
        if case .unsupported = self { return false }
        return true
    }
}

// MARK: - Response

nonisolated struct ScreenLabels: Sendable, Equatable {
    let preliminary: String?
}

/// A period switch: request the screen again with `param` set to one of `options`.
nonisolated struct ScreenRange: Sendable, Equatable {
    let param: String
    let options: [Int]
    let selected: Int
}

nonisolated struct ScreenResponse: Decodable, Sendable, Equatable {
    let key: String
    let enabled: Bool
    let lang: String?
    let title: String?
    let date: String?
    let generatedAt: String?
    let labels: ScreenLabels?
    /// Only a valid `ring` or `ring_row` is kept; anything else is nil.
    let hero: ScreenBlock?
    /// Body blocks in server order; broken ones are `.unsupported`.
    let blocks: [ScreenBlock]
    /// Number of JSON elements in `blocks` before validation.
    let wireBlockCount: Int
    private(set) var panels: [ExplanationResponse] = []
    /// Panels were sent, but none could be shown.
    private(set) var panelsRejected = false
    private(set) var explanation: ExplanationResponse?
    private(set) var timeline: [ScoreDetail.Day]?
    var workouts: WorkoutFeed? = nil
    /// A `hero` object was present on the wire (valid or not).
    let heroOnWire: Bool
    /// Catalog the server used (v2 responses only).
    let catalog: Int?
    /// Echoed normalized parameters, nil when absent. They are the request identity of the stored copy.
    let params: [String: String]?
    /// Period switch; nil when absent or inconsistent (param is not `days`, `selected` is not among `options`).
    let range: ScreenRange?
    /// Raw hint, seconds; use `refreshInterval`.
    let refreshAfterSeconds: Int?

    static let refreshBounds: ClosedRange<TimeInterval> = 30...900

    /// When to request again: the hint clamped to 30...900 s; nil without a positive hint.
    var refreshInterval: TimeInterval? {
        guard let s = refreshAfterSeconds, s > 0 else { return nil }
        return min(max(TimeInterval(s), Self.refreshBounds.lowerBound), Self.refreshBounds.upperBound)
    }

    var renderableBlocks: [ScreenBlock] { blocks.filter(\.isRenderable) }
    var hasRenderableHero: Bool { hero?.isRenderable ?? false }

    private enum CodingKeys: String, CodingKey {
        case key, enabled, lang, title, date, labels, hero, blocks, catalog, params, range, workouts, explanation, timeline, panels
        case generatedAt = "generated_at"
        case refreshAfterSeconds = "refresh_after_seconds"
    }

    private struct LabelsWire: Decodable {
        let preliminary: String?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            preliminary = ScreenWire.string(c, "preliminary")
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // `blocks` is required: a missing or non-array value is a failed response.
        let wire = try c.decode([ScreenWire.LenientBlock].self, forKey: .blocks)
        let acceptsMetric = (try? c.decode(String.self, forKey: .key)) == "metric" &&
            [6, 7].contains((try? c.decode(Int.self, forKey: .catalog)) ?? 0)
        blocks = wire.map { item in
            if case .metricSeries(let common, _) = item.block, !acceptsMetric {
                return .unsupported(id: common.id, type: "metric_series")
            }
            return item.block
        }
        wireBlockCount = wire.count
        key = (try? c.decode(String.self, forKey: .key)) ?? ""
        // Required: a malformed body must be a decode failure (snapshot kept), never `false`.
        enabled = try c.decode(Bool.self, forKey: .enabled)
        lang = try? c.decode(String.self, forKey: .lang)
        title = try? c.decode(String.self, forKey: .title)
        date = try? c.decode(String.self, forKey: .date)
        generatedAt = try? c.decode(String.self, forKey: .generatedAt)
        labels = (try? c.decode(LabelsWire.self, forKey: .labels)).map { ScreenLabels(preliminary: $0.preliminary) }
        heroOnWire = c.contains(.hero) && ((try? c.decodeNil(forKey: .hero)) == false)
        if heroOnWire, let h = try? c.decode(ScreenWire.LenientBlock.self, forKey: .hero) {
            switch h.block {
            case .ring, .ringRow: hero = h.block
            default: hero = nil
            }
        } else {
            hero = nil
        }
        catalog = try? c.decode(Int.self, forKey: .catalog)
        params = (try? c.decode([String: ScreenWire.LossyString].self, forKey: .params))
            .map { $0.compactMapValues(\.value).filter { !$0.key.isEmpty && !$0.value.isEmpty } }
        if enabled, key == "section", params?["section"] == "activity", (catalog ?? 1) >= 5 {
            workouts = try? c.decode(WorkoutFeed.self, forKey: .workouts)
        }
        if enabled, catalog == 9, let lang, !lang.isEmpty,
           let raw = try? c.decode([ScreenWire.Lossy<ExplanationResponse>].self, forKey: .panels) {
            let allowed: Set<String>
            switch (key, params?["section"]) {
            case ("sleep", _): allowed = ["sleep_duration", "sleep_score", "sleep_need"]
            case ("energy", _): allowed = ["strain", "stress"]
            case ("section", "activity"): allowed = ["activity"]
            case ("section", "cardio"): allowed = ["cardio"]
            default: allowed = []
            }
            let asOf: String?
            if case .ring(let ring) = hero { asOf = ring.common.asOf } else { asOf = nil }
            let independent = key == "section"
            var seen: Set<String> = []
            panels = raw.compactMap(\.value).filter { panel in
                guard let id = panel.key, allowed.contains(id), panel.lang == lang,
                      let day = panel.date, ScreenWire.isDate(day), independent || day == asOf,
                      !panel.title.isEmpty,
                      panel.blocks.first?.kind == .summary, panel.blocks.first?.text?.isEmpty == false else { return false }
                return seen.insert(id).inserted
            }
        }
        if enabled, catalog == 9, panels.isEmpty, c.contains(.panels), (try? c.decodeNil(forKey: .panels)) == false {
            panelsRejected = (try? c.decode([ScreenWire.Lossy<ExplanationResponse>].self, forKey: .panels))?.isEmpty != true
        }
        // Keep the ordinary ring if the extra explanation is missing or stale.
        if enabled, catalog == 8 || catalog == 9, case .ring(let ring) = hero,
           let detail = try? c.decode(ExplanationResponse.self, forKey: .explanation),
           (key == "energy" && detail.key == "energy") ||
           (key == "section" && params?["section"] == "recovery" && detail.key == "readiness"),
           let asOf = ring.common.asOf, !asOf.isEmpty, detail.date == asOf,
           let lang, detail.lang == lang, detail.value?.text == ring.valueText, !detail.blocks.isEmpty,
           ring.common.action.map({ $0.key == detail.key && $0.date == detail.date }) ?? true {
            explanation = detail
            if key == "energy" {
                timeline = try? c.decode([ScoreDetail.Day].self, forKey: .timeline)
            }
        }
        range = (try? c.decode(ScreenWire.RawRange.self, forKey: .range))?.validated()
        refreshAfterSeconds = try? c.decode(Int.self, forKey: .refreshAfterSeconds)
    }

    init(key: String, enabled: Bool, lang: String? = nil, title: String? = nil, date: String? = nil,
         generatedAt: String? = nil, labels: ScreenLabels? = nil, hero: ScreenBlock? = nil,
         blocks: [ScreenBlock] = [], wireBlockCount: Int? = nil, heroOnWire: Bool? = nil,
         catalog: Int? = nil, params: [String: String]? = nil, range: ScreenRange? = nil, refreshAfterSeconds: Int? = nil) {
        self.key = key
        self.enabled = enabled
        self.lang = lang
        self.title = title
        self.date = date
        self.generatedAt = generatedAt
        self.labels = labels
        self.hero = hero
        self.blocks = blocks
        self.wireBlockCount = wireBlockCount ?? blocks.count
        self.heroOnWire = heroOnWire ?? (hero != nil)
        self.catalog = catalog
        self.params = params
        self.range = range
        self.refreshAfterSeconds = refreshAfterSeconds
    }
}

/// A decoded screen with the exact bytes it came from (what the cache stores).
nonisolated struct ScreenPayload: Sendable, Equatable {
    let response: ScreenResponse
    let data: Data
    /// Account key (`ScreenCache.accountKey`) of the configuration the request was sent with.
    let account: String
    /// Parameters the request was sent with (the stored identity when the response echoes none).
    let requestParams: [String: String]

    init(response: ScreenResponse, data: Data, account: String, requestParams: [String: String] = [:]) {
        self.response = response
        self.data = data
        self.account = account
        self.requestParams = requestParams
    }
}

// MARK: - Outcome

nonisolated enum ScreenOutcome: Sendable, Equatable {
    case success(ScreenResponse)
    case empty(ScreenResponse)
    case failed

    /// Classifies an enabled response. A disabled response is not an outcome:
    /// the caller handles `enabled == false` before (it switches to the legacy
    /// screen and drops the snapshot).
    static func classify(_ response: ScreenResponse, expectedKey: String) -> ScreenOutcome {
        guard response.key == expectedKey else { return .failed }
        if !response.renderableBlocks.isEmpty || response.hasRenderableHero || response.workouts != nil || !response.panels.isEmpty { return .success(response) }
        if response.wireBlockCount == 0 && !response.heroOnWire && !response.panelsRejected { return .empty(response) }
        return .failed
    }
}

// MARK: - Lenient wire decoding

nonisolated private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

nonisolated enum ScreenWire {
    fileprivate static func string(_ c: KeyedDecodingContainer<AnyKey>, _ key: String) -> String? {
        guard let k = AnyKey(stringValue: key) else { return nil }
        return try? c.decode(String.self, forKey: k)
    }

    /// Decodes one array element. Never throws: a broken element is `.unsupported`.
    struct LenientBlock: Decodable {
        let block: ScreenBlock
        init(from decoder: Decoder) throws {
            if let raw = try? RawBlock(from: decoder) {
                block = raw.convert()
            } else {
                block = .unsupported(id: "", type: "")
            }
        }
    }

    /// Reads optional fields one by one: a field of the wrong type is nil, it never fails its element.
    private struct Fields {
        let c: KeyedDecodingContainer<AnyKey>
        init(_ decoder: Decoder) throws { c = try decoder.container(keyedBy: AnyKey.self) }

        func value<T: Decodable>(_ key: String, _ type: T.Type = T.self) -> T? {
            // decodeIfPresent: an explicit null is the same as absent.
            guard let k = AnyKey(stringValue: key) else { return nil }
            return (try? c.decodeIfPresent(T.self, forKey: k)) ?? nil
        }
        func has(_ key: String) -> Bool {
            guard let k = AnyKey(stringValue: key), c.contains(k) else { return false }
            return (try? c.decodeNil(forKey: k)) == false
        }
        func string(_ key: String) -> String? { value(key, String.self) }
        func double(_ key: String) -> Double? { value(key, Double.self) }
        func bool(_ key: String) -> Bool? { value(key, Bool.self) }
        func int(_ key: String) -> Int? { value(key, Int.self) }
        /// Elements that fail are left out, the others keep their order.
        func list<T: Decodable>(_ key: String, _ type: T.Type) -> [Lossy<T>]? { value(key, [Lossy<T>].self) }
        func strings(_ key: String) -> [String]? { list(key, String.self)?.compactMap(\.value) }
        func numbers(_ key: String) -> [String: Double]? { value(key, [String: Lossy<Double>].self)?.compactMapValues(\.value) }
    }

    fileprivate struct Lossy<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    private static func clean(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        return s
    }

    private static func amount(_ v: Double?) -> Double? {
        guard let v, v.isFinite, v >= 0 else { return nil }
        return v
    }

    private static func icon(_ raw: String?) -> ScreenIcon? { raw.flatMap(ScreenIcon.init(rawValue:)) }

    // Raw payloads: every field optional, validated in `convert`.
    private struct RawAction: Decodable {
        let kind, key, date, label: String?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            kind = f.string("kind"); key = f.string("key"); date = f.string("date"); label = f.string("label")
        }
    }
    private struct RawRing: Decodable {
        let value_text, caption, tone, accessibility_label: String?
        let fraction: Double?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            value_text = f.string("value_text"); caption = f.string("caption"); tone = f.string("tone")
            accessibility_label = f.string("accessibility_label"); fraction = f.double("fraction")
        }
    }
    private struct RawCard: Decodable {
        let title, value_text, icon, subtitle, as_of, state, tone, trend: String?
        let navigation: Lossy<RawNav>?
        let action: Lossy<RawAction>?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            title = f.string("title"); value_text = f.string("value_text"); icon = f.string("icon")
            subtitle = f.string("subtitle"); as_of = f.string("as_of"); state = f.string("state")
            tone = f.string("tone"); trend = f.string("trend")
            navigation = f.value("navigation"); action = f.value("action")
        }
    }
    private struct RawCards: Decodable {
        let items: [Lossy<RawCard>]?
        init(from decoder: Decoder) throws { items = try Fields(decoder).list("items", RawCard.self) }
    }
    private struct RawSegment: Decodable {
        let stage, label, value_text: String?
        let value: Double?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            stage = f.string("stage"); label = f.string("label"); value_text = f.string("value_text"); value = f.double("value")
        }
    }
    private struct RawBreakdown: Decodable {
        let segments: [Lossy<RawSegment>]?
        let note: String?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            segments = f.list("segments", RawSegment.self); note = f.string("note")
        }
    }
    private struct RawSeries: Decodable {
        let stage, label: String?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            stage = f.string("stage"); label = f.string("label")
        }
    }
    private struct RawPoint: Decodable {
        let date, text: String?
        /// A stage value that is not a number is left out; the point keeps the valid stages.
        let values: [String: Double]?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            date = f.string("date"); text = f.string("text"); values = f.numbers("values")
        }
    }
    private struct RawChart: Decodable {
        let unit, caption, accessibility_label: String?
        let series: [Lossy<RawSeries>]?
        let points: [Lossy<RawPoint>]?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            unit = f.string("unit"); caption = f.string("caption"); accessibility_label = f.string("accessibility_label")
            series = f.list("series", RawSeries.self); points = f.list("points", RawPoint.self)
        }
    }
    private struct RawRow: Decodable {
        let title, value_text, subtitle, icon, as_of, tone: String?
        let navigation: Lossy<RawNav>?
        let action: Lossy<RawAction>?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            title = f.string("title"); value_text = f.string("value_text"); subtitle = f.string("subtitle")
            icon = f.string("icon"); as_of = f.string("as_of"); tone = f.string("tone")
            navigation = f.value("navigation"); action = f.value("action")
        }
    }
    private struct RawList: Decodable {
        let rows: [Lossy<RawRow>]?
        let collapsed: Bool
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            rows = f.list("rows", RawRow.self)
            collapsed = f.bool("collapsed") ?? false
        }
    }
    private struct RawSlot: Decodable {
        let slot: String?
        init(from decoder: Decoder) throws { slot = try Fields(decoder).string("slot") }
    }

    // Catalog v2 raw payloads.
    private struct RawBand: Decodable {
        let low, high: Double?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            low = f.double("low"); high = f.double("high")
        }
    }
    private struct RawMonitor: Decodable {
        let key, title, value_text, state_text, range_text, as_of, explanation_key, explanation_date: String?
        let band: Lossy<RawBand>?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            key = f.string("key"); title = f.string("title"); value_text = f.string("value_text")
            state_text = f.string("state_text"); range_text = f.string("range_text"); as_of = f.string("as_of")
            explanation_key = f.string("explanation_key"); explanation_date = f.string("explanation_date")
            band = f.value("band")
        }
    }
    private struct RawNav: Decodable {
        let kind, label, screen, metric: String?
        let params: [String: String]?
        /// `params` was sent but is not a string map: the target is unclear, so the navigation is dropped.
        let paramsMalformed: Bool
        let monitor: Lossy<RawMonitor>?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            kind = f.string("kind"); label = f.string("label"); screen = f.string("screen"); metric = f.string("metric")
            params = f.value("params")
            paramsMalformed = f.has("params") && params == nil
            monitor = f.value("monitor")
        }
    }
    private struct RawBadge: Decodable {
        let text, tone: String?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            text = f.string("text"); tone = f.string("tone")
        }
    }
    private struct RawRingItem: Decodable {
        let id, title, value_text, caption, tone, as_of: String?
        let fraction: Double?
        let navigation: Lossy<RawNav>?
        let action: Lossy<RawAction>?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            id = f.string("id"); title = f.string("title"); value_text = f.string("value_text")
            caption = f.string("caption"); tone = f.string("tone"); as_of = f.string("as_of")
            fraction = f.double("fraction")
            navigation = f.value("navigation"); action = f.value("action")
        }
    }
    private struct RawRingRow: Decodable {
        let items: [Lossy<RawRingItem>]?
        init(from decoder: Decoder) throws { items = try Fields(decoder).list("items", RawRingItem.self) }
    }
    private struct RawValueSeries: Decodable {
        let id, label, color_token: String?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            id = f.string("id"); label = f.string("label"); color_token = f.string("color_token")
        }
    }
    private struct RawValuePoint: Decodable {
        let date, text: String?
        /// Values that are not numbers are left out; the point keeps the valid ones.
        let values: [String: Double]?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            date = f.string("date"); text = f.string("text"); values = f.numbers("values")
        }
    }
    private struct RawAxis: Decodable {
        let min, max: Double?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            min = f.double("min"); max = f.double("max")
        }
    }
    private struct RawValueChart: Decodable {
        let unit, caption, accessibility_label: String?
        let series: [Lossy<RawValueSeries>]?
        let points: [Lossy<RawValuePoint>]?
        let area, stacked, compact: Bool?
        let coverage_text: String?
        let axis: Lossy<RawAxis>?
        let band: Lossy<RawBand>?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            unit = f.string("unit"); caption = f.string("caption"); accessibility_label = f.string("accessibility_label")
            series = f.list("series", RawValueSeries.self); points = f.list("points", RawValuePoint.self)
            area = f.bool("area"); stacked = f.bool("stacked"); compact = f.bool("compact")
            coverage_text = f.string("coverage_text")
            axis = f.value("axis"); band = f.value("band")
        }
    }
    private struct RawText: Decodable {
        let title: String?
        /// A paragraph that is not a string is left out.
        let paragraphs: [String]?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            title = f.string("title"); paragraphs = f.strings("paragraphs")
        }
    }
    private struct RawStat: Decodable {
        let value_text, label, caption, as_of: String?
        let badge: Lossy<RawBadge>?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            value_text = f.string("value_text"); label = f.string("label"); caption = f.string("caption")
            as_of = f.string("as_of"); badge = f.value("badge")
        }
    }
    private struct RawCallout: Decodable {
        let title, body, tone, note: String?
        let badge: Lossy<RawBadge>?
        let lines: [String]?
        let navigation: Lossy<RawNav>?
        let action: Lossy<RawAction>?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            title = f.string("title"); body = f.string("body"); tone = f.string("tone"); note = f.string("note")
            badge = f.value("badge"); lines = f.strings("lines")
            navigation = f.value("navigation"); action = f.value("action")
        }
    }
    private struct RawTileRange: Decodable {
        let low, high, value: Double?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            low = f.double("low"); high = f.double("high"); value = f.double("value")
        }
    }
    private struct RawTile: Decodable {
        let id, title, value_text, icon, state_text, tone, range_text, note, as_of: String?
        let range: Lossy<RawTileRange>?
        let navigation: Lossy<RawNav>?
        let action: Lossy<RawAction>?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            id = f.string("id"); title = f.string("title"); value_text = f.string("value_text"); icon = f.string("icon")
            state_text = f.string("state_text"); tone = f.string("tone"); range_text = f.string("range_text")
            note = f.string("note"); as_of = f.string("as_of")
            range = f.value("range"); navigation = f.value("navigation"); action = f.value("action")
        }
    }
    private struct RawTileGrid: Decodable {
        let tiles: [Lossy<RawTile>]?
        init(from decoder: Decoder) throws { tiles = try Fields(decoder).list("tiles", RawTile.self) }
    }

    private struct RawComparisonRow: Decodable {
        let value_label, baseline_label, change_label: String?
        let id, label, value_text, baseline_text, change_text, status, status_text, tone, trend, coverage_text: String?
        let days, days_with_data, previous_days_with_data: Int?
        let navigation: Lossy<RawNav>?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            id = f.string("id"); label = f.string("label"); value_text = f.string("value_text")
            baseline_text = f.string("baseline_text"); change_text = f.string("change_text")
            value_label = f.string("value_label"); baseline_label = f.string("baseline_label")
            change_label = f.string("change_label")
            status = f.string("status"); status_text = f.string("status_text"); tone = f.string("tone")
            trend = f.string("trend"); coverage_text = f.string("coverage_text")
            days = f.int("days"); days_with_data = f.int("days_with_data")
            previous_days_with_data = f.int("previous_days_with_data")
            navigation = f.value("navigation")
        }
    }
    private struct RawComparison: Decodable {
        let from, to, previous_from, previous_to, period_text, note: String?
        let value_label, baseline_label, change_label: String?
        let rows: [Lossy<RawComparisonRow>]?
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            from = f.string("from"); to = f.string("to"); previous_from = f.string("previous_from")
            previous_to = f.string("previous_to"); period_text = f.string("period_text"); note = f.string("note")
            value_label = f.string("value_label"); baseline_label = f.string("baseline_label")
            change_label = f.string("change_label")
            rows = f.list("rows", RawComparisonRow.self)
        }
    }

    struct LossyString: Decodable {
        let value: String?
        init(from decoder: Decoder) throws { value = try? String(from: decoder) }
    }

    struct RawRange: Decodable {
        let param: String?
        let options: [Int]?
        let selected: Int?

        /// `days` only, with a positive option list that contains `selected`.
        func validated() -> ScreenRange? {
            guard param == "days", let options, !options.isEmpty, options.allSatisfy({ $0 > 0 }),
                  let selected, options.contains(selected) else { return nil }
            return ScreenRange(param: "days", options: options, selected: selected)
        }
    }

    private static func tone(_ raw: String?) -> ScreenTone? {
        guard let raw, !raw.isEmpty else { return nil }
        return ScreenTone(raw: raw)
    }

    fileprivate static func isDate(_ s: String) -> Bool {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]), (1...12).contains(m), d >= 1 else { return false }
        var c = DateComponents(); c.year = y; c.month = m; c.day = 1
        let cal = Calendar(identifier: .gregorian)
        guard let first = cal.date(from: c), let days = cal.range(of: .day, in: .month, for: first) else { return false }
        return days.contains(d)
    }

    private static func band(_ raw: Lossy<RawBand>?) -> ScreenBand? {
        guard let b = raw?.value, let low = b.low, let high = b.high, low.isFinite, high.isFinite, low <= high else { return nil }
        return ScreenBand(low: low, high: high)
    }

    private static func action(_ raw: Lossy<RawAction>?) -> ScreenAction? {
        guard let a = raw?.value, a.kind == "open_explanation",
              let key = clean(a.key), let date = clean(a.date), let label = clean(a.label) else { return nil }
        return ScreenAction(key: key, date: date, label: label)
    }

    private static func badge(_ raw: Lossy<RawBadge>?) -> ScreenBadge? {
        guard let b = raw?.value, let text = clean(b.text) else { return nil }
        return ScreenBadge(text: text, tone: ScreenTone(raw: b.tone))
    }

    /// A valid navigation, or nil (unknown kind, missing fields, target outside the closed tables).
    private static func navigation(_ raw: Lossy<RawNav>?) -> ScreenNavigation? {
        guard let n = raw?.value, !n.paramsMalformed, let label = clean(n.label) else { return nil }
        switch n.kind {
        case "open_screen":
            guard let screen = clean(n.screen), clean(n.metric) == nil, n.monitor == nil else { return nil }
            let params = n.params ?? [:]
            guard ScreenNavigationTargets.isValid(screen: screen, params: params) else { return nil }
            return ScreenNavigation(label: label, target: .screen(key: screen, params: params))
        case "open_metric":
            guard let metric = clean(n.metric), clean(n.screen) == nil, n.params == nil else { return nil }
            guard let rawMonitor = n.monitor else {
                return ScreenNavigation(label: label, target: .metric(key: metric, monitor: nil))
            }
            // A monitor that is present must be valid as a whole; otherwise the navigation is dropped.
            guard let m = rawMonitor.value, let key = clean(m.key),
                  ScreenNavigationTargets.monitorMetrics[key] == metric else { return nil }
            var band: ScreenBand?
            if let rawBand = m.band {
                guard key != "wrist_temp", let b = Self.band(rawBand) else { return nil }
                band = b
            }
            let asOf = clean(m.as_of).flatMap { isDate($0) ? $0 : nil }
            let explanationDate = clean(m.explanation_date).flatMap { isDate($0) ? $0 : nil }
            let monitor = ScreenMonitor(key: key, title: clean(m.title), valueText: clean(m.value_text),
                                        stateText: clean(m.state_text), rangeText: clean(m.range_text), asOf: asOf,
                                        explanationKey: clean(m.explanation_key), explanationDate: explanationDate, band: band)
            return ScreenNavigation(label: label, target: .metric(key: metric, monitor: monitor))
        default:
            return nil
        }
    }

    /// Shared validation of `chart_line` / `chart_bar`; nil when a required field is missing.
    private static func valueChart(_ c: RawValueChart?, common: ScreenBlockCommon, bar: Bool) -> ScreenValueChartBlock? {
        guard let c, clean(c.unit) != nil, let rawPoints = c.points else { return nil }
        var seenSeries = Set<String>()
        let series = (c.series ?? []).compactMap { $0.value }.compactMap { s -> ScreenValueSeries? in
            guard let id = clean(s.id), let label = clean(s.label), seenSeries.insert(id).inserted else { return nil }
            return ScreenValueSeries(id: id, label: label, colorToken: clean(s.color_token))
        }
        guard !series.isEmpty else { return nil }
        var seenDates = Set<String>()
        let points = rawPoints.compactMap { $0.value }.compactMap { p -> ScreenValuePoint? in
            guard let d = clean(p.date), isDate(d), let values = p.values, seenDates.insert(d).inserted else { return nil }
            return ScreenValuePoint(date: d, values: values.filter { seenSeries.contains($0.key) && $0.value.isFinite },
                                    text: clean(p.text))
        }
        var axis: ScreenAxis?
        if let a = c.axis?.value {
            let lo = a.min.flatMap { $0.isFinite ? $0 : nil }
            let hi = a.max.flatMap { $0.isFinite ? $0 : nil }
            let consistent = (a.min == nil || lo != nil) && (a.max == nil || hi != nil) && (lo == nil || hi == nil || lo! <= hi!)
            if consistent, lo != nil || hi != nil { axis = ScreenAxis(min: lo, max: hi) }
        }
        return ScreenValueChartBlock(common: common, unit: ScreenUnit(raw: c.unit), series: series, points: points,
                                     area: c.area ?? false, stacked: bar && (c.stacked ?? false), axis: axis,
                                     band: band(c.band), caption: clean(c.caption),
                                     accessibilityLabel: clean(c.accessibility_label), compact: c.compact ?? false,
                                     unambiguousPoints: points.count == rawPoints.count &&
                                        rawPoints.allSatisfy { ($0.value?.values?.count ?? 0) <= 1 },
                                     coverageText: clean(c.coverage_text))
    }

    private struct RawBlock: Decodable {
        let id, type, title, as_of, state: String?
        let action: Lossy<RawAction>?
        let ring: Lossy<RawRing>?
        let value_cards: Lossy<RawCards>?
        let breakdown: Lossy<RawBreakdown>?
        let chart_stacked: Lossy<RawChart>?
        let list: Lossy<RawList>?
        let insight_slot: Lossy<RawSlot>?
        let navigation: Lossy<RawNav>?
        let ring_row: Lossy<RawRingRow>?
        let chart_line: Lossy<RawValueChart>?
        let chart_bar: Lossy<RawValueChart>?
        let metric_series: Lossy<MetricSeries>?
        let text: Lossy<RawText>?
        let stat: Lossy<RawStat>?
        let callout: Lossy<RawCallout>?
        let tile_grid: Lossy<RawTileGrid>?
        let comparison: Lossy<RawComparison>?

        /// Every common field is read on its own: a mistyped optional is nil and the block stays.
        init(from decoder: Decoder) throws {
            let f = try Fields(decoder)
            id = f.string("id"); type = f.string("type"); title = f.string("title"); as_of = f.string("as_of")
            state = f.string("state")
            action = f.value("action"); navigation = f.value("navigation")
            ring = f.value("ring"); value_cards = f.value("value_cards"); breakdown = f.value("breakdown")
            chart_stacked = f.value("chart_stacked"); list = f.value("list"); insight_slot = f.value("insight_slot")
            ring_row = f.value("ring_row"); chart_line = f.value("chart_line"); chart_bar = f.value("chart_bar")
            metric_series = f.value("metric_series")
            text = f.value("text"); stat = f.value("stat"); callout = f.value("callout"); tile_grid = f.value("tile_grid")
            comparison = f.value("comparison")
        }

        func convert() -> ScreenBlock {
            let id = self.id ?? ""
            let type = self.type ?? ""
            let unsupported = ScreenBlock.unsupported(id: id, type: type)
            guard !id.isEmpty else { return unsupported }

            let common = ScreenBlockCommon(id: id, title: ScreenWire.clean(title), asOf: ScreenWire.clean(as_of),
                                           state: ScreenState(raw: state), action: ScreenWire.action(self.action),
                                           navigation: ScreenWire.navigation(self.navigation))

            switch type {
            case "ring":
                guard let r = ring?.value, let v = ScreenWire.clean(r.value_text), let c = ScreenWire.clean(r.caption) else { return unsupported }
                let fraction = r.fraction.flatMap { $0.isFinite && $0 >= 0 && $0 <= 1 ? $0 : nil }
                return .ring(ScreenRingBlock(common: common, valueText: v, caption: c, fraction: fraction,
                                             tone: ScreenTone(raw: r.tone),
                                             accessibilityLabel: ScreenWire.clean(r.accessibility_label)))
            case "value_cards":
                let items = (value_cards?.value?.items ?? []).compactMap { $0.value }.compactMap { i -> ScreenValueCard? in
                    guard let t = ScreenWire.clean(i.title), let v = ScreenWire.clean(i.value_text) else { return nil }
                    return ScreenValueCard(title: t, valueText: v, icon: ScreenWire.icon(i.icon),
                                           subtitle: ScreenWire.clean(i.subtitle), asOf: ScreenWire.clean(i.as_of),
                                           state: ScreenState(raw: i.state), tone: ScreenWire.tone(i.tone),
                                           trend: i.trend.flatMap(ScreenTrend.init(rawValue:)),
                                           navigation: ScreenWire.navigation(i.navigation), action: ScreenWire.action(i.action))
                }
                guard !items.isEmpty else { return unsupported }
                return .valueCards(ScreenValueCardsBlock(common: common, items: Array(items.prefix(3))))
            case "breakdown":
                guard let b = breakdown?.value else { return unsupported }
                let segments = (b.segments ?? []).compactMap { $0.value }.compactMap { s -> ScreenSegment? in
                    guard let stage = ScreenWire.clean(s.stage), let l = ScreenWire.clean(s.label),
                          let vt = ScreenWire.clean(s.value_text), let value = ScreenWire.amount(s.value) else { return nil }
                    return ScreenSegment(stage: stage, kind: ScreenStage(raw: stage), label: l, value: value, valueText: vt)
                }
                let note = ScreenWire.clean(b.note)
                guard !segments.isEmpty || note != nil else { return unsupported }
                return .breakdown(ScreenBreakdownBlock(common: common, segments: segments, note: note))
            case "chart_stacked":
                guard let c = chart_stacked?.value, ScreenWire.clean(c.unit) != nil, let rawPoints = c.points else { return unsupported }
                let series = (c.series ?? []).compactMap { $0.value }.compactMap { s -> ScreenChartSeries? in
                    guard let stage = ScreenWire.clean(s.stage), let l = ScreenWire.clean(s.label) else { return nil }
                    return ScreenChartSeries(stage: stage, kind: ScreenStage(raw: stage), label: l)
                }
                guard !series.isEmpty else { return unsupported }
                var seen = Set<String>()
                let points = rawPoints.compactMap { $0.value }.compactMap { p -> ScreenStackedPoint? in
                    guard let d = ScreenWire.clean(p.date), let values = p.values, seen.insert(d).inserted else { return nil }
                    return ScreenStackedPoint(date: d, values: values.filter { $0.value.isFinite && $0.value >= 0 },
                                              text: ScreenWire.clean(p.text))
                }
                return .chartStacked(ScreenChartStackedBlock(
                    common: common, unit: ScreenUnit(raw: c.unit), series: series, points: points,
                    caption: ScreenWire.clean(c.caption), accessibilityLabel: ScreenWire.clean(c.accessibility_label)))
            case "list":
                guard let payload = list?.value else { return unsupported }
                let rows = (payload.rows ?? []).compactMap { $0.value }.compactMap { r -> ScreenListRow? in
                    guard let t = ScreenWire.clean(r.title) else { return nil }
                    return ScreenListRow(title: t, valueText: ScreenWire.clean(r.value_text), subtitle: ScreenWire.clean(r.subtitle),
                                         icon: ScreenWire.icon(r.icon), asOf: ScreenWire.clean(r.as_of),
                                         tone: ScreenWire.tone(r.tone), navigation: ScreenWire.navigation(r.navigation),
                                         action: ScreenWire.action(r.action))
                }
                guard !rows.isEmpty else { return unsupported }
                return .list(ScreenListBlock(common: common, rows: rows, collapsed: payload.collapsed))
            case "insight_slot":
                guard let slot = insight_slot?.value?.slot, ["sleep", "recovery", "energy", "today"].contains(slot) else { return unsupported }
                return .insightSlot(ScreenInsightSlotBlock(common: common, slot: slot))
            case "ring_row":
                var seen = Set<String>()
                let items = (ring_row?.value?.items ?? []).compactMap { $0.value }.compactMap { i -> ScreenRingItem? in
                    guard let id = ScreenWire.clean(i.id), let t = ScreenWire.clean(i.title), let v = ScreenWire.clean(i.value_text),
                          seen.insert(id).inserted else { return nil }
                    let fraction = i.fraction.flatMap { $0.isFinite && $0 >= 0 && $0 <= 1 ? $0 : nil }
                    return ScreenRingItem(id: id, title: t, valueText: v, fraction: fraction, caption: ScreenWire.clean(i.caption),
                                          tone: ScreenTone(raw: i.tone), asOf: ScreenWire.clean(i.as_of),
                                          navigation: ScreenWire.navigation(i.navigation), action: ScreenWire.action(i.action))
                }
                guard !items.isEmpty else { return unsupported }
                return .ringRow(ScreenRingRowBlock(common: common, items: Array(items.prefix(3))))
            case "chart_line":
                guard let b = ScreenWire.valueChart(chart_line?.value, common: common, bar: false) else { return unsupported }
                return .chartLine(b)
            case "chart_bar":
                guard let b = ScreenWire.valueChart(chart_bar?.value, common: common, bar: true) else { return unsupported }
                return .chartBar(b)
            case "metric_series":
                guard let series = metric_series?.value else { return unsupported }
                return .metricSeries(common, series)
            case "text":
                let paragraphs = (text?.value?.paragraphs ?? []).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                guard !paragraphs.isEmpty else { return unsupported }
                return .text(ScreenTextBlock(common: common, title: ScreenWire.clean(text?.value?.title), paragraphs: paragraphs))
            case "stat":
                guard let s = stat?.value, let v = ScreenWire.clean(s.value_text), let l = ScreenWire.clean(s.label) else { return unsupported }
                return .stat(ScreenStatBlock(common: common, valueText: v, label: l, caption: ScreenWire.clean(s.caption),
                                             badge: ScreenWire.badge(s.badge), asOf: ScreenWire.clean(s.as_of)))
            case "callout":
                guard let c = callout?.value, let t = ScreenWire.clean(c.title) else { return unsupported }
                let lines = (c.lines ?? []).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                return .callout(ScreenCalloutBlock(common: common, title: t, body: ScreenWire.clean(c.body),
                                                   badge: ScreenWire.badge(c.badge), lines: lines, tone: ScreenWire.tone(c.tone),
                                                   note: ScreenWire.clean(c.note), navigation: ScreenWire.navigation(c.navigation),
                                                   action: ScreenWire.action(c.action)))
            case "tile_grid":
                var seen = Set<String>()
                let tiles = (tile_grid?.value?.tiles ?? []).compactMap { $0.value }.compactMap { t -> ScreenTile? in
                    guard let id = ScreenWire.clean(t.id), let title = ScreenWire.clean(t.title), let v = ScreenWire.clean(t.value_text),
                          seen.insert(id).inserted else { return nil }
                    var range: ScreenTileRange?
                    if let r = t.range?.value, let lo = r.low, let hi = r.high, let val = r.value,
                       lo.isFinite, hi.isFinite, val.isFinite, lo <= hi {
                        range = ScreenTileRange(low: lo, high: hi, value: val)
                    }
                    return ScreenTile(id: id, title: title, valueText: v, icon: ScreenWire.icon(t.icon),
                                      stateText: ScreenWire.clean(t.state_text), tone: ScreenWire.tone(t.tone), range: range,
                                      rangeText: ScreenWire.clean(t.range_text), note: ScreenWire.clean(t.note),
                                      asOf: ScreenWire.clean(t.as_of), navigation: ScreenWire.navigation(t.navigation),
                                      action: ScreenWire.action(t.action))
                }
                guard !tiles.isEmpty else { return unsupported }
                return .tileGrid(ScreenTileGridBlock(common: common, tiles: tiles))
            case "comparison":
                guard let c = comparison?.value, let period = ScreenWire.clean(c.period_text) else { return unsupported }
                var seen = Set<String>()
                let rows = (c.rows ?? []).compactMap { $0.value }.compactMap { r -> ScreenComparisonRow? in
                    guard let id = ScreenWire.clean(r.id), let label = ScreenWire.clean(r.label),
                          let statusText = ScreenWire.clean(r.status_text), seen.insert(id).inserted else { return nil }
                    let knownStatus = r.status.flatMap(ScreenComparisonStatus.init(rawValue:)) != nil
                    return ScreenComparisonRow(
                        id: id, label: label, valueText: ScreenWire.clean(r.value_text),
                        baselineText: ScreenWire.clean(r.baseline_text), changeText: ScreenWire.clean(r.change_text),
                        valueLabel: ScreenWire.clean(r.value_label) ?? ScreenWire.clean(c.value_label),
                        baselineLabel: ScreenWire.clean(r.baseline_label) ?? ScreenWire.clean(c.baseline_label),
                        changeLabel: ScreenWire.clean(r.change_label) ?? ScreenWire.clean(c.change_label),
                        status: ScreenComparisonStatus(raw: r.status), statusText: statusText, statusKnown: knownStatus,
                        tone: knownStatus ? ScreenTone(raw: r.tone) : .neutral, trend: r.trend.flatMap(ScreenTrend.init(rawValue:)),
                        days: r.days, daysWithData: r.days_with_data, previousDaysWithData: r.previous_days_with_data,
                        coverageText: ScreenWire.clean(r.coverage_text), navigation: ScreenWire.navigation(r.navigation))
                }
                guard !rows.isEmpty else { return unsupported }
                return .comparison(ScreenComparisonBlock(
                    common: common, from: ScreenWire.clean(c.from), to: ScreenWire.clean(c.to),
                    previousFrom: ScreenWire.clean(c.previous_from), previousTo: ScreenWire.clean(c.previous_to),
                    periodText: period, note: ScreenWire.clean(c.note), rows: rows))
            default:
                return unsupported
            }
        }
    }
}
