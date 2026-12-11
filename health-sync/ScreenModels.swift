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
    case hours, minutes, unknown
    init(raw: String?) {
        switch raw {
        case "hours": self = .hours
        case "minutes": self = .minutes
        default: self = .unknown
        }
    }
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
}

/// The only v1 action: open an explanation. Anything else is dropped.
nonisolated struct ScreenAction: Sendable, Equatable {
    let key: String
    let date: String
    let label: String
}

// MARK: - Block payloads

nonisolated struct ScreenBlockCommon: Sendable, Equatable {
    let id: String
    let title: String?
    let asOf: String?
    let state: ScreenState
    let action: ScreenAction?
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
}

nonisolated struct ScreenListBlock: Sendable, Equatable {
    let common: ScreenBlockCommon
    let rows: [ScreenListRow]
}

nonisolated struct ScreenInsightSlotBlock: Sendable, Equatable {
    let common: ScreenBlockCommon
    /// sleep, recovery or energy.
    let slot: String
}

nonisolated enum ScreenBlock: Sendable, Equatable, Identifiable {
    case ring(ScreenRingBlock)
    case valueCards(ScreenValueCardsBlock)
    case breakdown(ScreenBreakdownBlock)
    case chartStacked(ScreenChartStackedBlock)
    case list(ScreenListBlock)
    case insightSlot(ScreenInsightSlotBlock)
    case unsupported(id: String, type: String)

    var id: String {
        switch self {
        case .ring(let b): b.common.id
        case .valueCards(let b): b.common.id
        case .breakdown(let b): b.common.id
        case .chartStacked(let b): b.common.id
        case .list(let b): b.common.id
        case .insightSlot(let b): b.common.id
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

nonisolated struct ScreenResponse: Decodable, Sendable, Equatable {
    let key: String
    let enabled: Bool
    let lang: String?
    let title: String?
    let date: String?
    let generatedAt: String?
    let labels: ScreenLabels?
    /// Only a valid `ring` is kept; anything else is nil.
    let hero: ScreenBlock?
    /// Body blocks in server order; broken ones are `.unsupported`.
    let blocks: [ScreenBlock]
    /// Number of JSON elements in `blocks` before validation.
    let wireBlockCount: Int
    /// A `hero` object was present on the wire (valid or not).
    let heroOnWire: Bool

    var renderableBlocks: [ScreenBlock] { blocks.filter(\.isRenderable) }
    var hasRenderableHero: Bool { hero?.isRenderable ?? false }

    private enum CodingKeys: String, CodingKey {
        case key, enabled, lang, title, date, labels, hero, blocks
        case generatedAt = "generated_at"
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
        blocks = wire.map(\.block)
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
        if heroOnWire, let h = try? c.decode(ScreenWire.LenientBlock.self, forKey: .hero), case .ring = h.block {
            hero = h.block
        } else {
            hero = nil
        }
    }

    init(key: String, enabled: Bool, lang: String? = nil, title: String? = nil, date: String? = nil,
         generatedAt: String? = nil, labels: ScreenLabels? = nil, hero: ScreenBlock? = nil,
         blocks: [ScreenBlock] = [], wireBlockCount: Int? = nil, heroOnWire: Bool? = nil) {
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
    }
}

/// A decoded screen with the exact bytes it came from (what the cache stores).
nonisolated struct ScreenPayload: Sendable, Equatable {
    let response: ScreenResponse
    let data: Data
    /// Account key (`ScreenCache.accountKey`) of the configuration the request was sent with.
    let account: String

    init(response: ScreenResponse, data: Data, account: String = "") {
        self.response = response
        self.data = data
        self.account = account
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
        if !response.renderableBlocks.isEmpty || response.hasRenderableHero { return .success(response) }
        if response.wireBlockCount == 0 && !response.heroOnWire { return .empty(response) }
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

    private struct Lossy<T: Decodable>: Decodable {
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
    private struct RawAction: Decodable { let kind, key, date, label: String? }
    private struct RawRing: Decodable {
        let value_text, caption, tone, accessibility_label: String?
        let fraction: Double?
    }
    private struct RawCard: Decodable {
        let title, value_text, icon, subtitle, as_of, state: String?
    }
    private struct RawCards: Decodable { let items: [Lossy<RawCard>]? }
    private struct RawSegment: Decodable {
        let stage, label, value_text: String?
        let value: Double?
    }
    private struct RawBreakdown: Decodable {
        let segments: [Lossy<RawSegment>]?
        let note: String?
    }
    private struct RawSeries: Decodable { let stage, label: String? }
    private struct RawPoint: Decodable {
        let date, text: String?
        let values: [String: Double]?
    }
    private struct RawChart: Decodable {
        let unit, caption, accessibility_label: String?
        let series: [Lossy<RawSeries>]?
        let points: [Lossy<RawPoint>]?
    }
    private struct RawRow: Decodable { let title, value_text, subtitle, icon, as_of: String? }
    private struct RawList: Decodable { let rows: [Lossy<RawRow>]? }
    private struct RawSlot: Decodable { let slot: String? }

    private struct RawBlock: Decodable {
        let id, type, title, as_of, state: String?
        let action: Lossy<RawAction>?
        let ring: Lossy<RawRing>?
        let value_cards: Lossy<RawCards>?
        let breakdown: Lossy<RawBreakdown>?
        let chart_stacked: Lossy<RawChart>?
        let list: Lossy<RawList>?
        let insight_slot: Lossy<RawSlot>?

        func convert() -> ScreenBlock {
            let id = self.id ?? ""
            let type = self.type ?? ""
            let unsupported = ScreenBlock.unsupported(id: id, type: type)
            guard !id.isEmpty else { return unsupported }

            var action: ScreenAction?
            if let a = self.action?.value, a.kind == "open_explanation",
               let key = ScreenWire.clean(a.key), let date = ScreenWire.clean(a.date), let label = ScreenWire.clean(a.label) {
                action = ScreenAction(key: key, date: date, label: label)
            }
            let common = ScreenBlockCommon(id: id, title: ScreenWire.clean(title), asOf: ScreenWire.clean(as_of),
                                           state: ScreenState(raw: state), action: action)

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
                                           state: ScreenState(raw: i.state))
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
                let rows = (list?.value?.rows ?? []).compactMap { $0.value }.compactMap { r -> ScreenListRow? in
                    guard let t = ScreenWire.clean(r.title) else { return nil }
                    return ScreenListRow(title: t, valueText: ScreenWire.clean(r.value_text), subtitle: ScreenWire.clean(r.subtitle),
                                         icon: ScreenWire.icon(r.icon), asOf: ScreenWire.clean(r.as_of))
                }
                guard !rows.isEmpty else { return unsupported }
                return .list(ScreenListBlock(common: common, rows: rows))
            case "insight_slot":
                guard let slot = insight_slot?.value?.slot, ["sleep", "recovery", "energy"].contains(slot) else { return unsupported }
                return .insightSlot(ScreenInsightSlotBlock(common: common, slot: slot))
            default:
                return unsupported
            }
        }
    }
}
