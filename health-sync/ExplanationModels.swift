import Foundation

// MARK: - Explanations v1/v2 (GET /api/explanations/{key})
//
// The server renders a typed list of display blocks; the client only draws
// them. Decoding is deliberately lenient: every field is optional, `null` is
// treated as missing, unknown block types and tones never fail the decode.

enum ExplanationTone: Sendable, Equatable {
    case positive, negative, neutral, warning, info

    /// Unknown or missing tones fall back to neutral.
    init(raw: String?) {
        switch raw {
        case "positive": self = .positive
        case "negative": self = .negative
        case "warning":  self = .warning
        case "info":     self = .info
        default:         self = .neutral
        }
    }
}

struct ExplanationValue: Decodable, Sendable, Equatable {
    let text: String
    let band: String?

    enum CodingKeys: String, CodingKey { case text, band }

    init(text: String = "", band: String? = nil) {
        self.text = text
        self.band = band
    }

    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
            self.init()
            return
        }
        self.init(text: (try? c.decodeIfPresent(String.self, forKey: .text)) ?? "",
                  band: try? c.decodeIfPresent(String.self, forKey: .band))
    }
}

struct ExplanationTerm: Decodable, Sendable, Equatable, Identifiable {
    let label: String
    let text: String
    let tone: ExplanationTone
    let isResult: Bool
    var id: String { "\(label)|\(text)|\(isResult)" }

    enum CodingKeys: String, CodingKey { case label, text, tone, result }

    init(label: String = "", text: String = "", tone: ExplanationTone = .neutral, isResult: Bool = false) {
        self.label = label
        self.text = text
        self.tone = tone
        self.isResult = isResult
    }

    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
            self.init()
            return
        }
        self.init(label: (try? c.decodeIfPresent(String.self, forKey: .label)) ?? "",
                  text: (try? c.decodeIfPresent(String.self, forKey: .text)) ?? "",
                  tone: ExplanationTone(raw: try? c.decodeIfPresent(String.self, forKey: .tone)),
                  isResult: (try? c.decodeIfPresent(Bool.self, forKey: .result)) ?? false)
    }
}

/// Entry-point keys are open strings from the server; blank means absent.
enum ExplanationKey {
    static func normalized(_ key: String?) -> String? {
        guard let key, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return key
    }
}

struct ExplanationItem: Decodable, Sendable, Equatable {
    let label: String?
    let text: String
    /// Only sizes a bar; never displayed.
    let value: Double?
    let detail: String?
    let tone: ExplanationTone
    /// Another explanation this row links to (`hrv`, `resting_hr`, …).
    /// Missing, null or blank means the row is not a link.
    let explanationKey: String?

    enum CodingKeys: String, CodingKey {
        case label, text, value, detail, tone
        case explanationKey = "explanation_key"
    }

    init(label: String? = nil, text: String = "", value: Double? = nil,
         detail: String? = nil, tone: ExplanationTone = .neutral, explanationKey: String? = nil) {
        self.label = label
        self.text = text
        self.value = value
        self.detail = detail
        self.tone = tone
        self.explanationKey = ExplanationKey.normalized(explanationKey)
    }

    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
            self.init()
            return
        }
        self.init(label: try? c.decodeIfPresent(String.self, forKey: .label),
                  text: (try? c.decodeIfPresent(String.self, forKey: .text)) ?? "",
                  value: try? c.decodeIfPresent(Double.self, forKey: .value),
                  detail: try? c.decodeIfPresent(String.self, forKey: .detail),
                  tone: ExplanationTone(raw: try? c.decodeIfPresent(String.self, forKey: .tone)),
                  explanationKey: try? c.decodeIfPresent(String.self, forKey: .explanationKey))
    }
}

struct ExplanationBlock: Decodable, Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case summary, equation, contributions, changes, facts, notes, text
        case unknown(String)

        init(raw: String?) {
            switch raw {
            case "summary":       self = .summary
            case "equation":      self = .equation
            case "contributions": self = .contributions
            case "changes":       self = .changes
            case "facts":         self = .facts
            case "notes":         self = .notes
            case "text":          self = .text
            default:              self = .unknown(raw ?? "")
            }
        }

        var isKnown: Bool {
            if case .unknown = self { return false }
            return true
        }
    }

    let kind: Kind
    let title: String?
    let tone: ExplanationTone
    let scale: Double?
    let terms: [ExplanationTerm]
    let items: [ExplanationItem]
    let text: String?
    /// Summary only: the one thing worth doing about it.
    let action: String?
    /// 1 = summary, 2 = main details, 3 = technical details. Missing on an
    /// older server, which means main details.
    let level: Int?

    /// Technical blocks (equation, z-scores) sit behind "More details".
    var isTechnical: Bool { (level ?? 2) >= 3 }

    enum CodingKeys: String, CodingKey { case type, title, tone, scale, terms, items, text, action, level }

    init(kind: Kind, title: String? = nil, tone: ExplanationTone = .neutral, scale: Double? = nil,
         terms: [ExplanationTerm] = [], items: [ExplanationItem] = [], text: String? = nil,
         action: String? = nil, level: Int? = nil) {
        self.kind = kind
        self.title = title
        self.tone = tone
        self.scale = scale
        self.terms = terms
        self.items = items
        self.text = text
        self.action = action
        self.level = level
    }

    /// Never throws, so one malformed block cannot drop its neighbours.
    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
            self.init(kind: .unknown(""))
            return
        }
        self.init(kind: Kind(raw: try? c.decodeIfPresent(String.self, forKey: .type)),
                  title: try? c.decodeIfPresent(String.self, forKey: .title),
                  tone: ExplanationTone(raw: try? c.decodeIfPresent(String.self, forKey: .tone)),
                  scale: try? c.decodeIfPresent(Double.self, forKey: .scale),
                  terms: (try? c.decodeIfPresent([ExplanationTerm].self, forKey: .terms)) ?? [],
                  items: (try? c.decodeIfPresent([ExplanationItem].self, forKey: .items)) ?? [],
                  text: try? c.decodeIfPresent(String.self, forKey: .text),
                  action: try? c.decodeIfPresent(String.self, forKey: .action),
                  level: try? c.decodeIfPresent(Int.self, forKey: .level))
    }
}

struct ExplanationResponse: Decodable, Sendable, Equatable {
    let key: String?
    let date: String?
    let ruleVersion: String?
    let lang: String?
    let title: String
    let value: ExplanationValue?
    let status: String?
    /// Known block types only, in server order.
    let blocks: [ExplanationBlock]

    enum CodingKeys: String, CodingKey {
        case key, date, lang, title, value, status, blocks
        case ruleVersion = "rule_version"
    }

    init(key: String? = nil, date: String? = nil, ruleVersion: String? = nil, lang: String? = nil,
         title: String = "", value: ExplanationValue? = nil, status: String? = nil,
         blocks: [ExplanationBlock] = []) {
        self.key = key
        self.date = date
        self.ruleVersion = ruleVersion
        self.lang = lang
        self.title = title
        self.value = value
        self.status = status
        self.blocks = blocks.filter { $0.kind.isKnown }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(key: try? c.decodeIfPresent(String.self, forKey: .key),
                  date: try? c.decodeIfPresent(String.self, forKey: .date),
                  ruleVersion: try? c.decodeIfPresent(String.self, forKey: .ruleVersion),
                  lang: try? c.decodeIfPresent(String.self, forKey: .lang),
                  title: (try? c.decodeIfPresent(String.self, forKey: .title)) ?? "",
                  value: try? c.decodeIfPresent(ExplanationValue.self, forKey: .value),
                  status: try? c.decodeIfPresent(String.self, forKey: .status),
                  blocks: (try? c.decodeIfPresent([ExplanationBlock].self, forKey: .blocks)) ?? [])
    }
}

/// `GET /api/sleep/comparison`. Only the explanation entry point is read; the
/// numbers the server computes are shown inside the explanation itself.
struct SleepComparisonResponse: Decodable, Sendable, Equatable {
    let explanationKey: String?

    enum CodingKeys: String, CodingKey { case explanationKey = "explanation_key" }

    init(explanationKey: String? = nil) { self.explanationKey = explanationKey }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let key = try? c.decodeIfPresent(String.self, forKey: .explanationKey)
        self.init(explanationKey: key?.isEmpty == false ? key : nil)
    }
}
