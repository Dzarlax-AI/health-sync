import Foundation

// MARK: - Category event definition (no HealthKit types — avoids @MainActor inference)

nonisolated struct CategoryEventDef: Sendable {
    enum ValueKind: Sendable, Equatable {
        case durationMinutes
        case count
        /// `qty` is looked up in `values` by the raw `HKCategorySample.value`.
        case value
    }
    let identifierRaw: String
    let name: String
    let kind: ValueKind
    /// Wire unit for `.value` rows; nil keeps "min"/"count" chosen by `kind`.
    var unit: String? = nil
    /// Raw `HKCategorySample.value` -> qty. A raw value that is absent skips the sample.
    var values: [Int: Double] = [:]
    var cycleStart: CycleStartDef? = nil

    struct CycleStartDef: Sendable {
        let name: String
        let metadataKey: String
    }
}

/// One point produced from a category sample, before date and source formatting.
nonisolated struct CategoryEventPoint: Sendable, Equatable {
    let name: String
    let units: String
    let value: Double
}

nonisolated extension CategoryEventDef {
    var serverUnits: String {
        switch kind {
        case .durationMinutes: return "min"
        case .count: return "count"
        case .value: return unit ?? "count"
        }
    }

    /// Encodes one category sample. Returns no points when the raw value is
    /// not in the table of a `.value` row, and an extra cycle-start point when
    /// the sample is flagged as the first day of a cycle.
    func points(rawValue: Int, start: Date, end: Date, cycleStarted: Bool) -> [CategoryEventPoint] {
        let qty: Double
        switch kind {
        case .durationMinutes: qty = end.timeIntervalSince(start) / 60.0
        case .count: qty = 1.0
        case .value:
            guard let mapped = values[rawValue] else { return [] }
            qty = mapped
        }
        var out = [CategoryEventPoint(name: name, units: serverUnits, value: qty)]
        if cycleStarted, let cycleStart {
            out.append(CategoryEventPoint(name: cycleStart.name, units: "count", value: 1))
        }
        return out
    }

    /// Reads the cycle-start flag from sample metadata (Bool or NSNumber).
    func cycleStartFlag(in metadata: [String: Any]?) -> Bool {
        guard let key = cycleStart?.metadataKey, let raw = metadata?[key] else { return false }
        if let flag = raw as? Bool { return flag }
        return (raw as? NSNumber)?.boolValue ?? false
    }
}

// MARK: - State of Mind definition (no HealthKit types)

nonisolated struct StateOfMindDef: Sendable {
    enum Kind: Sendable, Equatable { case momentaryEmotion, dailyMood }
    let name: String
    let unit: String
    let kind: Kind
}

nonisolated struct StateOfMindReading: Sendable, Equatable {
    let kind: StateOfMindDef.Kind
    let valence: Double
    let date: Date
    let source: String
    var device: MetricSource? = nil
}

nonisolated extension StateOfMindDef {
    /// One MetricData per definition that has at least one reading of its kind.
    static func metrics(definitions: [StateOfMindDef], readings: [StateOfMindReading],
                        formatDate: (Date) -> String) -> [MetricData] {
        definitions.compactMap { def in
            let samples = readings.filter { $0.kind == def.kind }.map {
                MetricSample.qty(date: formatDate($0.date), value: $0.valence, source: $0.source)
            }
            return samples.isEmpty ? nil : MetricData(name: def.name, units: def.unit, data: samples,
                                                          sources: Set(readings.compactMap(\.device)))
        }
    }
}

// MARK: - Sleep phase accumulator
// Raw values of HKCategoryValueSleepAnalysis (no HealthKit import needed):
//   0=inBed  1=asleep(legacy)  2=awake  3=asleepUnspecified  4=asleepCore  5=asleepDeep  6=asleepREM

struct SleepPhases: Sendable {
    var deep:  Double = 0
    var rem:   Double = 0
    var core:  Double = 0
    var awake: Double = 0
    var total: Double = 0

    mutating func apply(value: Int, hours: Double) {
        switch value {
        case 5:        deep  += hours; total += hours
        case 6:        rem   += hours; total += hours
        case 1, 3, 4:  core  += hours; total += hours
        case 2:        awake += hours
        default:       break
        }
    }
}
