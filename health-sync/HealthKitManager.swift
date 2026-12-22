@preconcurrency import HealthKit
import CryptoKit
import Foundation

// MARK: - Metric definition

nonisolated struct MetricDef: Sendable {
    let identifier: HKQuantityTypeIdentifier
    let name: String
    let unit: HKUnit
    let serverUnits: String
    let isSUM: Bool
    let useAvgField: Bool

    init(identifier: HKQuantityTypeIdentifier, unit: HKUnit, useAvgField: Bool) {
        guard let definition = HealthKitIngress.quantities[identifier.rawValue] else {
            preconditionFailure("Missing HealthKit ingress definition for \(identifier.rawValue)")
        }
        self.identifier = identifier
        self.name = definition.name
        self.unit = unit
        self.serverUnits = definition.unit
        self.isSUM = definition.hourlySum
        self.useAvgField = useAvgField
    }
}


// MARK: - Sleep samples

/// The fields of one `HKCategorySample` sleep sample that the sleep
/// aggregation reads. Plain values keep `buildSleep` pure and testable.
nonisolated struct SleepSampleRecord: Sendable, Equatable {
    /// `HKObject.uuid.uuidString`; part of the night coverage generation.
    let uuid: String
    let source: String
    let value: Int
    let start: Date
    let end: Date
}

/// Everything `buildSleep` derives from one read window.
nonisolated struct SleepBuild: Sendable {
    let metrics: [MetricData]
    let nightSleepCoverage: [NightSleepCoverage]
    let sleepPeriodCoverage: [SleepPeriodCoverage]
    let completedSleepEpisodes: [CompletedSleepEpisode]
}

// MARK: - HealthKitManager

actor HealthKitManager: HealthDataFetching {
    static let shared = HealthKitManager()
    // Accessible from same-module extensions in other files (e.g. WorkoutSync.swift)
    // that issue HKSampleQueries against this actor's store.
    let store = HKHealthStore()
    private var activeQueries: [UUID: () -> Void] = [:]

    /// Ensures cancellation and a delayed HealthKit callback can resume a
    /// continuation only once.
    private final class QueryGate<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Value, Error>?
        private var result: Result<Value, Error>?

        func install(_ continuation: CheckedContinuation<Value, Error>) {
            lock.lock(); defer { lock.unlock() }
            if let result { continuation.resume(with: result) }
            else { self.continuation = continuation }
        }

        func resolve(_ result: Result<Value, Error>) {
            lock.lock(); defer { lock.unlock() }
            guard self.result == nil else { return }
            self.result = result
            continuation?.resume(with: result)
            continuation = nil
        }
    }

    func runQuery<Value>(
        _ build: (@escaping (Result<Value, Error>) -> Void) -> HKQuery
    ) async throws -> Value {
        guard await !ViewerMode.isRequired else { throw CancellationError() }
        let id = UUID()
        let gate = QueryGate<Value>()
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                gate.install(continuation)
                let query = build { result in
                    gate.resolve(result)
                    Task { self.removeActiveQuery(id) }
                }
                activeQueries[id] = {
                    self.store.stop(query)
                    gate.resolve(.failure(CancellationError()))
                }
                store.execute(query)
            }
        }, onCancel: {
            Task { await self.cancelActiveQuery(id) }
        })
    }

    private func removeActiveQuery(_ id: UUID) { activeQueries[id] = nil }
    private func cancelActiveQuery(_ id: UUID) { activeQueries.removeValue(forKey: id)?() }

    // MARK: - Metric catalogue

    nonisolated static let avgMetrics: [MetricDef] =
        vitalsMetrics + bodyMetrics + gaitMetrics + runningMetrics + cyclingMetrics
        + cardioMetrics + environmentMetrics + dietaryMetrics + effortMetrics

    nonisolated static let sumMetrics: [MetricDef] = activitySumMetrics + distanceSumMetrics

    nonisolated static let categoryEvents = HealthKitIngress.categoryEvents

    // MARK: Vitals

    nonisolated private static let vitalsMetrics: [MetricDef] = [
        .init(identifier: .heartRate,
              unit: .count().unitDivided(by: .minute()), useAvgField: true),
        .init(identifier: .heartRateVariabilitySDNN,
              unit: .secondUnit(with: .milli), useAvgField: false),
        .init(identifier: .oxygenSaturation,
              unit: .percent(), useAvgField: false),
        .init(identifier: .respiratoryRate,
              unit: .count().unitDivided(by: .minute()), useAvgField: false),
        .init(identifier: .restingHeartRate,
              unit: .count().unitDivided(by: .minute()), useAvgField: false),
        .init(identifier: .walkingHeartRateAverage,
              unit: .count().unitDivided(by: .minute()), useAvgField: false),
        .init(identifier: .heartRateRecoveryOneMinute,
              unit: .count().unitDivided(by: .minute()), useAvgField: false),
        .init(identifier: .bloodPressureSystolic,
              unit: .millimeterOfMercury(), useAvgField: false),
        .init(identifier: .bloodPressureDiastolic,
              unit: .millimeterOfMercury(), useAvgField: false),
        .init(identifier: .vo2Max,
              unit: HKUnit(from: "ml/kg·min"), useAvgField: false),
        .init(identifier: .appleSleepingWristTemperature,
              unit: .degreeCelsius(), useAvgField: false),
        .init(identifier: .bloodGlucose,
              unit: HKUnit(from: "mg/dL"), useAvgField: false),
        .init(identifier: .bodyTemperature,
              unit: .degreeCelsius(), useAvgField: false),
        .init(identifier: .peripheralPerfusionIndex,
              unit: .percent(), useAvgField: false),
        .init(identifier: .bloodAlcoholContent,
              unit: .percent(), useAvgField: false),
        .init(identifier: .insulinDelivery,
              unit: .internationalUnit(), useAvgField: false),
        .init(identifier: .peakExpiratoryFlowRate,
              unit: .liter().unitDivided(by: .minute()), useAvgField: false),
        .init(identifier: .forcedVitalCapacity,
              unit: .liter(), useAvgField: false),
        .init(identifier: .forcedExpiratoryVolume1,
              unit: .liter(), useAvgField: false),
        // HealthKit stores this rate as a plain count (events per hour).
        .init(identifier: .appleSleepingBreathingDisturbances,
              unit: .count(), useAvgField: false),
        .init(identifier: .basalBodyTemperature,
              unit: .degreeCelsius(), useAvgField: false),
    ]

    // MARK: Workout effort

    nonisolated private static let effortMetrics: [MetricDef] = [
        .init(identifier: .workoutEffortScore,
              unit: HKUnit.appleEffortScore(), useAvgField: false),
        .init(identifier: .estimatedWorkoutEffortScore,
              unit: HKUnit.appleEffortScore(), useAvgField: false),
    ]

    // MARK: Body composition

    nonisolated private static let bodyMetrics: [MetricDef] = [
        .init(identifier: .bodyMass,
              unit: .gramUnit(with: .kilo), useAvgField: false),
        .init(identifier: .bodyFatPercentage,
              unit: .percent(), useAvgField: false),
        .init(identifier: .bodyMassIndex,
              unit: .count(), useAvgField: false),
        .init(identifier: .leanBodyMass,
              unit: .gramUnit(with: .kilo), useAvgField: false),
        .init(identifier: .height,
              unit: .meter(), useAvgField: false),
        .init(identifier: .waistCircumference,
              unit: .meterUnit(with: .centi), useAvgField: false),
    ]

    // MARK: Gait & mobility

    nonisolated private static let gaitMetrics: [MetricDef] = [
        .init(identifier: .walkingSpeed,
              unit: .meter().unitDivided(by: .second()), useAvgField: false),
        .init(identifier: .walkingStepLength,
              unit: .meter(), useAvgField: false),
        .init(identifier: .walkingDoubleSupportPercentage,
              unit: .percent(), useAvgField: false),
        .init(identifier: .walkingAsymmetryPercentage,
              unit: .percent(), useAvgField: false),
        .init(identifier: .stairAscentSpeed,
              unit: .meter().unitDivided(by: .second()), useAvgField: false),
        .init(identifier: .stairDescentSpeed,
              unit: .meter().unitDivided(by: .second()), useAvgField: false),
        .init(identifier: .appleWalkingSteadiness,
              unit: .percent(), useAvgField: false),
        .init(identifier: .sixMinuteWalkTestDistance,
              unit: .meter(), useAvgField: false),
        .init(identifier: .numberOfTimesFallen,
              unit: .count(), useAvgField: false),
    ]

    // MARK: Running metrics

    nonisolated private static let runningMetrics: [MetricDef] = [
        .init(identifier: .runningPower,
              unit: .watt(), useAvgField: false),
        .init(identifier: .runningSpeed,
              unit: .meter().unitDivided(by: .second()), useAvgField: false),
        .init(identifier: .runningStrideLength,
              unit: .meter(), useAvgField: false),
        .init(identifier: .runningVerticalOscillation,
              unit: .meterUnit(with: .centi), useAvgField: false),
        .init(identifier: .runningGroundContactTime,
              unit: .secondUnit(with: .milli), useAvgField: false),
    ]

    // MARK: Cycling metrics

    nonisolated private static let cyclingMetrics: [MetricDef] = [
        .init(identifier: .cyclingPower,
              unit: .watt(), useAvgField: false),
        .init(identifier: .cyclingSpeed,
              unit: .meter().unitDivided(by: .second()), useAvgField: false),
        .init(identifier: .cyclingCadence,
              unit: .count().unitDivided(by: .minute()), useAvgField: false),
        .init(identifier: .cyclingFunctionalThresholdPower,
              unit: .watt(), useAvgField: false),
    ]

    // MARK: Cardio & fitness

    nonisolated private static let cardioMetrics: [MetricDef] = [
        .init(identifier: .physicalEffort,
              unit: HKUnit(from: "kcal/hr·kg"), useAvgField: false),
        .init(identifier: .underwaterDepth,
              unit: .meter(), useAvgField: false),
        .init(identifier: .waterTemperature,
              unit: .degreeCelsius(), useAvgField: false),
    ]

    // MARK: Environment & sensors

    nonisolated private static let environmentMetrics: [MetricDef] = [
        .init(identifier: .environmentalAudioExposure,
              unit: .decibelAWeightedSoundPressureLevel(), useAvgField: false),
        .init(identifier: .headphoneAudioExposure,
              unit: .decibelAWeightedSoundPressureLevel(), useAvgField: false),
        .init(identifier: .environmentalSoundReduction,
              unit: .decibelAWeightedSoundPressureLevel(), useAvgField: false),
        .init(identifier: .uvExposure,
              unit: .count(), useAvgField: false),
    ]

    // MARK: Dietary — individual meal samples

    nonisolated private static let dietaryMetrics: [MetricDef] = [
        .init(identifier: .dietaryEnergyConsumed,
              unit: .kilocalorie(), useAvgField: false),
        .init(identifier: .dietaryProtein,
              unit: .gram(), useAvgField: false),
        .init(identifier: .dietaryFatTotal,
              unit: .gram(), useAvgField: false),
        .init(identifier: .dietaryFatSaturated,
              unit: .gram(), useAvgField: false),
        .init(identifier: .dietaryFatPolyunsaturated,
              unit: .gram(), useAvgField: false),
        .init(identifier: .dietaryFatMonounsaturated,
              unit: .gram(), useAvgField: false),
        .init(identifier: .dietaryCarbohydrates,
              unit: .gram(), useAvgField: false),
        .init(identifier: .dietarySugar,
              unit: .gram(), useAvgField: false),
        .init(identifier: .dietaryFiber,
              unit: .gram(), useAvgField: false),
        .init(identifier: .dietaryCholesterol,
              unit: .gramUnit(with: .milli), useAvgField: false),
        .init(identifier: .dietarySodium,
              unit: .gramUnit(with: .milli), useAvgField: false),
        .init(identifier: .dietaryPotassium,
              unit: .gramUnit(with: .milli), useAvgField: false),
        .init(identifier: .dietaryCalcium,
              unit: .gramUnit(with: .milli), useAvgField: false),
        .init(identifier: .dietaryIron,
              unit: .gramUnit(with: .milli), useAvgField: false),
        .init(identifier: .dietaryPhosphorus,
              unit: .gramUnit(with: .milli), useAvgField: false),
        .init(identifier: .dietaryMagnesium,
              unit: .gramUnit(with: .milli), useAvgField: false),
        .init(identifier: .dietaryZinc,
              unit: .gramUnit(with: .milli), useAvgField: false),
        .init(identifier: .dietaryCopper,
              unit: .gramUnit(with: .milli), useAvgField: false),
        .init(identifier: .dietaryManganese,
              unit: .gramUnit(with: .milli), useAvgField: false),
        .init(identifier: .dietarySelenium,
              unit: .gramUnit(with: .micro), useAvgField: false),
        .init(identifier: .dietaryIodine,
              unit: .gramUnit(with: .micro), useAvgField: false),
        .init(identifier: .dietaryVitaminA,
              unit: .gramUnit(with: .micro), useAvgField: false),
        .init(identifier: .dietaryVitaminB6,
              unit: .gramUnit(with: .milli), useAvgField: false),
        .init(identifier: .dietaryVitaminB12,
              unit: .gramUnit(with: .micro), useAvgField: false),
        .init(identifier: .dietaryVitaminC,
              unit: .gramUnit(with: .milli), useAvgField: false),
        .init(identifier: .dietaryVitaminD,
              unit: .gramUnit(with: .micro), useAvgField: false),
        .init(identifier: .dietaryVitaminE,
              unit: .gramUnit(with: .milli), useAvgField: false),
        .init(identifier: .dietaryVitaminK,
              unit: .gramUnit(with: .micro), useAvgField: false),
        .init(identifier: .dietaryThiamin,
              unit: .gramUnit(with: .milli), useAvgField: false),
        .init(identifier: .dietaryRiboflavin,
              unit: .gramUnit(with: .milli), useAvgField: false),
        .init(identifier: .dietaryNiacin,
              unit: .gramUnit(with: .milli), useAvgField: false),
        .init(identifier: .dietaryPantothenicAcid,
              unit: .gramUnit(with: .milli), useAvgField: false),
        .init(identifier: .dietaryFolate,
              unit: .gramUnit(with: .micro), useAvgField: false),
        .init(identifier: .dietaryBiotin,
              unit: .gramUnit(with: .micro), useAvgField: false),
        .init(identifier: .dietaryMolybdenum,
              unit: .gramUnit(with: .micro), useAvgField: false),
        .init(identifier: .dietaryCaffeine,
              unit: .gramUnit(with: .milli), useAvgField: false),
        .init(identifier: .dietaryWater,
              unit: .literUnit(with: .milli), useAvgField: false),
        .init(identifier: .numberOfAlcoholicBeverages,
              unit: .count(), useAvgField: false),
    ]

    // MARK: Activity SUM (hourly aggregates)

    nonisolated private static let activitySumMetrics: [MetricDef] = [
        .init(identifier: .stepCount,
              unit: .count(), useAvgField: false),
        .init(identifier: .activeEnergyBurned,
              unit: .kilocalorie(), useAvgField: false),
        .init(identifier: .basalEnergyBurned,
              unit: .kilocalorie(), useAvgField: false),
        .init(identifier: .appleExerciseTime,
              unit: .minute(), useAvgField: false),
        .init(identifier: .appleStandTime,
              unit: .minute(), useAvgField: false),
        .init(identifier: .flightsClimbed,
              unit: .count(), useAvgField: false),
        .init(identifier: .timeInDaylight,
              unit: .minute(), useAvgField: false),
        .init(identifier: .swimmingStrokeCount,
              unit: .count(), useAvgField: false),
    ]

    // MARK: Distance SUM

    nonisolated private static let distanceSumMetrics: [MetricDef] = [
        .init(identifier: .distanceWalkingRunning,
              unit: .meterUnit(with: .kilo), useAvgField: false),
        .init(identifier: .distanceCycling,
              unit: .meterUnit(with: .kilo), useAvgField: false),
        .init(identifier: .distanceSwimming,
              unit: .meterUnit(with: .kilo), useAvgField: false),
    ]

    // MARK: - Read types

    static var allReadTypes: Set<HKObjectType> {
        var types: Set<HKObjectType> = []
        for m in avgMetrics + sumMetrics {
            types.insert(HKQuantityType(m.identifier))
        }
        for e in categoryEvents {
            if let t = HKObjectType.categoryType(forIdentifier: HKCategoryTypeIdentifier(rawValue: e.identifierRaw)) {
                types.insert(t)
            }
        }
        if !HealthKitIngress.stateOfMind.isEmpty {
            types.insert(HKSampleType.stateOfMindType())
        }
        types.insert(HKObjectType.categoryType(forIdentifier: .sleepAnalysis)!)
        types.insert(HKObjectType.workoutType())
        // Read-only for workout distance totals (`statistics(for:)` needs
        // read access to the type); never uploaded as metric keys.
        for id in workoutDistanceReadTypes { types.insert(HKQuantityType(id)) }
        return types
    }

    /// Every workout distance type: those with a metric key are already read
    /// above; the rest (snow sports, wheelchair, rowing, paddle sports,
    /// skating, cross-country skiing) are read only for workout distance.
    nonisolated static var workoutDistanceReadTypes: [HKQuantityTypeIdentifier] { WorkoutDistance.allTypes }

    // MARK: - Authorization

    func requestAuthorization() async throws {
        guard await !ViewerMode.isRequired, HKHealthStore.isHealthDataAvailable() else {
            throw HKError(.errorHealthDataUnavailable)
        }
        try await store.requestAuthorization(toShare: [], read: Self.allReadTypes)
    }

    func authorizationRequestNeeded() async -> Bool {
        guard await !ViewerMode.isRequired, HKHealthStore.isHealthDataAvailable() else { return false }
        return (try? await store.statusForAuthorizationRequest(toShare: [], read: Self.allReadTypes)) == .shouldRequest
    }

    // MARK: - Fetch all

    func fetchAll(since: Date, until: Date? = nil, includeSleep: Bool = true) async throws -> HealthPayload {
        async let avg    = fetchAVGMetrics(since: since, until: until)
        async let sum    = fetchSUMMetrics(since: since, until: until)
        async let events = fetchCategoryEvents(since: since, until: until)
        var metrics = try await avg + sum + events
        var nightSleepCoverage: [NightSleepCoverage] = []
        var sleepPeriodCoverage: [SleepPeriodCoverage] = []
        var completedSleepEpisodes: [CompletedSleepEpisode] = []
        if includeSleep {
            let sleep = try await fetchSleep(since: since, until: until)
            metrics += sleep.metrics
            nightSleepCoverage = sleep.nightSleepCoverage
            sleepPeriodCoverage = sleep.sleepPeriodCoverage
            completedSleepEpisodes = sleep.completedSleepEpisodes
        }
        return HealthPayload(
            metrics: metrics.filter { !$0.data.isEmpty },
            nightSleepCoverage: nightSleepCoverage,
            sleepPeriodCoverage: sleepPeriodCoverage,
            completedSleepEpisodes: completedSleepEpisodes
        )
    }

    /// Group-aware entry point for the durable sync engine. Return the payload
    /// rather than bare samples: sleep coverage is an attestation for the
    /// accompanying `night_sleep_total` records and must never be dropped on
    /// its way to the uploader.
    func fetchMetrics(groups: Set<MetricGroup>, since: Date, until: Date?) async throws -> HealthPayload {
        try await fetchMetrics(groups: groups, since: since, until: until, candidateBundles: nil)
    }

    func fetchMetrics(groups: Set<MetricGroup>, since: Date, until: Date?,
                      candidateBundles: Set<String>) async throws -> HealthPayload {
        try await fetchMetrics(groups: groups, since: since, until: until, candidateBundles: Optional(candidateBundles))
    }

    /// One history metrics chunk: the regular reads of these (non-sleep)
    /// groups, but every raw record is owned by the chunk containing its
    /// start instant and every hourly bucket by the chunk containing its hour
    /// start, so adjacent chunks and 413 pieces never emit a record twice.
    /// Dates are formatted and hours anchored in the job's time zone.
    func fetchHistoryMetrics(groups: Set<MetricGroup>, since: Date, until: Date,
                             timeZone: TimeZone) async throws -> HealthPayload {
        try await fetchMetrics(groups: groups.subtracting([.sleep]), since: since, until: until,
                               candidateBundles: nil, options: .history(timeZone))
    }

    /// A history metrics piece split by metric: the same reads, limited to
    /// the definitions behind `keys` (a definition stays when its cycle
    /// start key is asked for).
    func fetchHistoryMetrics(groups: Set<MetricGroup>, keys: Set<String>, since: Date, until: Date,
                             timeZone: TimeZone) async throws -> HealthPayload {
        try await fetchMetrics(groups: groups.subtracting([.sleep]), since: since, until: until,
                               candidateBundles: nil, options: .history(timeZone), keys: keys)
    }

    /// Debug census for the export manifest: sleep samples per source
    /// bundle, year and value, so an export shows which sources HealthKit
    /// returns (and with which values) before any session building.
    func sleepSourceCensus(since: Date, until: Date, timeZone: TimeZone) async throws -> [String: [String: [String: Int]]] {
        let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis)!
        let pred = HKQuery.predicateForSamples(withStart: since, end: until, options: .strictStartDate)
        let rows: [SleepCensusRow] = try await runQuery { completion in
            HKSampleQuery(sampleType: sleepType, predicate: pred, limit: HKObjectQueryNoLimit,
                          sortDescriptors: nil) { _, raw, err in
                if let err { completion(.failure(err)); return }
                completion(.success(((raw as? [HKCategorySample]) ?? []).map {
                    SleepCensusRow(bundle: $0.sourceRevision.source.bundleIdentifier, start: $0.startDate, value: $0.value)
                }))
            }
        }
        return Self.sleepCensus(rows, timeZone: timeZone)
    }

    nonisolated struct SleepCensusRow: Sendable {
        let bundle: String
        let start: Date
        let value: Int
    }

    nonisolated static func sleepCensus(_ rows: [SleepCensusRow], timeZone: TimeZone) -> [String: [String: [String: Int]]] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var census: [String: [String: [String: Int]]] = [:]
        for row in rows {
            let year = String(calendar.component(.year, from: row.start))
            census[row.bundle, default: [:]][year, default: [:]][sleepValueName(row.value), default: 0] += 1
        }
        return census
    }

    nonisolated static func sleepValueName(_ raw: Int) -> String {
        switch HKCategoryValueSleepAnalysis(rawValue: raw) {
        case .inBed: "inBed"
        case .asleepUnspecified: "asleepUnspecified"
        case .awake: "awake"
        case .asleepCore: "asleepCore"
        case .asleepDeep: "asleepDeep"
        case .asleepREM: "asleepREM"
        case .none, .some: "value\(raw)"
        }
    }

    private func fetchMetrics(groups: Set<MetricGroup>, since: Date, until: Date?,
                              candidateBundles: Set<String>?,
                              options: HealthReadOptions = .regular,
                              keys: Set<String>? = nil) async throws -> HealthPayload {
        func wanted(_ defs: [MetricDef]) -> [MetricDef] { keys.map { k in defs.filter { k.contains($0.name) } } ?? defs }
        var metrics: [MetricData] = []
        var sleepCandidateCapture: SleepCandidateCapture?
        var nightSleepCoverage: [NightSleepCoverage] = []
        var sleepPeriodCoverage: [SleepPeriodCoverage] = []
        var completedSleepEpisodes: [CompletedSleepEpisode] = []

        if groups.contains(.vitals) {
            metrics += try await fetchAVGMetrics(definitions: wanted(Self.vitalsMetrics), since: since, until: until, options: options)
        }
        if groups.contains(.activity) {
            metrics += try await fetchAVGMetrics(
                definitions: wanted(Self.gaitMetrics + Self.runningMetrics + Self.cyclingMetrics + Self.effortMetrics),
                since: since, until: until, options: options
            )
            metrics += try await fetchSUMMetrics(definitions: wanted(Self.sumMetrics), since: since, until: until, options: options)
        }
        if groups.contains(.sleep) {
            let sleep = try await fetchSleep(since: since, until: until, candidateBundles: candidateBundles)
            sleepCandidateCapture = sleep.candidateCapture
            metrics += sleep.metrics
            nightSleepCoverage = sleep.nightSleepCoverage
            sleepPeriodCoverage = sleep.sleepPeriodCoverage
            completedSleepEpisodes = sleep.completedSleepEpisodes
        }
        if groups.contains(.other) {
            metrics += try await fetchAVGMetrics(
                definitions: wanted(Self.bodyMetrics + Self.cardioMetrics + Self.environmentMetrics + Self.dietaryMetrics),
                since: since, until: until, options: options
            )
            let events = keys.map { k in
                Self.categoryEvents.filter { k.contains($0.name) || ($0.cycleStart.map { k.contains($0.name) } ?? false) }
            } ?? Self.categoryEvents
            metrics += try await fetchCategoryEvents(definitions: events, since: since, until: until, options: options)
            let moods = keys.map { k in HealthKitIngress.stateOfMind.filter { k.contains($0.name) } } ?? HealthKitIngress.stateOfMind
            if !moods.isEmpty {
                metrics += try await fetchStateOfMind(definitions: moods, since: since, until: until, options: options)
            }
        }
        return HealthPayload(
            metrics: metrics.filter { !$0.data.isEmpty },
            nightSleepCoverage: nightSleepCoverage,
            sleepPeriodCoverage: sleepPeriodCoverage,
            completedSleepEpisodes: completedSleepEpisodes,
            sleepCandidateCapture: sleepCandidateCapture
        )
    }

    /// Fetches only the given metric names (the one-time history backfill of
    /// types that were added after the user's first sync).
    func fetchNewTypes(keys: Set<String>, since: Date, until: Date?) async throws -> HealthPayload {
        var metrics: [MetricData] = []
        let avg = (Self.avgMetrics).filter { keys.contains($0.name) }
        if !avg.isEmpty {
            metrics += try await fetchAVGMetrics(definitions: avg, since: since, until: until)
        }
        let sums = Self.sumMetrics.filter { keys.contains($0.name) }
        if !sums.isEmpty {
            metrics += try await fetchSUMMetrics(definitions: sums, since: since, until: until)
        }
        let events = Self.categoryEvents.filter {
            keys.contains($0.name) || ($0.cycleStart.map { keys.contains($0.name) } ?? false)
        }
        if !events.isEmpty {
            metrics += try await fetchCategoryEvents(definitions: events, since: since, until: until)
        }
        let moods = HealthKitIngress.stateOfMind.filter { keys.contains($0.name) }
        if !moods.isEmpty {
            metrics += try await fetchStateOfMind(definitions: moods, since: since, until: until)
        }
        return HealthPayload(metrics: metrics.filter { !$0.data.isEmpty })
    }

    /// Metric names that belong to each sync group, used to decide which new
    /// types are eligible for the history backfill.
    nonisolated static func readKeys(for groups: Set<MetricGroup>) -> Set<String> {
        var keys: Set<String> = []
        if groups.contains(.vitals) { keys.formUnion(vitalsMetrics.map(\.name)) }
        if groups.contains(.activity) {
            keys.formUnion((gaitMetrics + runningMetrics + cyclingMetrics + effortMetrics + sumMetrics).map(\.name))
        }
        if groups.contains(.other) {
            keys.formUnion((bodyMetrics + cardioMetrics + environmentMetrics + dietaryMetrics).map(\.name))
            for e in categoryEvents {
                keys.insert(e.name)
                if let cycle = e.cycleStart { keys.insert(cycle.name) }
            }
            keys.formUnion(HealthKitIngress.stateOfMind.map(\.name))
        }
        return keys
    }

    /// HealthKit queries are non-throwing to stop, so the first incremental
    /// migration keeps this explicit protocol hook while individual query
    /// wrappers are upgraded below. Cancellation still prevents an old engine
    /// run from publishing after its owning background task expires.
    /// One deep-history sleep chunk: no candidate journal, no empty periods,
    /// and only the wake dates the chunk owns (§3.1 of the history plan).
    func fetchHistorySleep(since: Date, until: Date, publishWakeDates: ClosedRange<String>,
                           timeZone: TimeZone) async throws -> HealthPayload {
        let sleep = try await fetchSleep(since: since, until: until, candidateBundles: nil,
                                         emitEmptyPeriods: false, publishWakeDates: publishWakeDates,
                                         timeZone: timeZone)
        return HealthPayload(
            metrics: sleep.metrics.filter { !$0.data.isEmpty },
            nightSleepCoverage: sleep.nightSleepCoverage,
            sleepPeriodCoverage: sleep.sleepPeriodCoverage,
            completedSleepEpisodes: sleep.completedSleepEpisodes
        )
    }

    /// Every sample type a history run of this scope reads: quantities and
    /// category events of the metric groups, State of Mind, sleep, workouts.
    nonisolated static func historySampleTypes(_ scope: HistoryScope) -> [HKSampleType] {
        let keys = readKeys(for: scope.metricGroups)
        var types: [HKSampleType] = (avgMetrics + sumMetrics)
            .filter { keys.contains($0.name) }
            .map { HKQuantityType($0.identifier) }
        types += categoryEvents
            .filter { keys.contains($0.name) }
            .compactMap { HKObjectType.categoryType(forIdentifier: HKCategoryTypeIdentifier(rawValue: $0.identifierRaw)) }
        if HealthKitIngress.stateOfMind.contains(where: { keys.contains($0.name) }) {
            types.append(HKSampleType.stateOfMindType())
        }
        if scope.sleep { types.append(HKObjectType.categoryType(forIdentifier: .sleepAnalysis)!) }
        if scope.workouts { types.append(HKObjectType.workoutType()) }
        return types
    }

    /// The start of the earliest stored sample a history run of this scope
    /// would send. Used for the "all time" depth; errors are thrown, never
    /// swallowed, so a failed discovery cannot shorten the run.
    func earliestSampleDate(scope: HistoryScope) async throws -> Date? {
        var earliest: Date?
        for type in Self.historySampleTypes(scope) {
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
            let first: Date? = try await runQuery { completion in
                HKSampleQuery(sampleType: type, predicate: nil, limit: 1, sortDescriptors: [sort]) { _, raw, err in
                    if let err { completion(.failure(err)); return }
                    completion(.success(raw?.first?.startDate))
                }
            }
            if let first { earliest = min(earliest ?? first, first) }
        }
        return earliest
    }

    /// The sample predicate of a read: overlap for regular sync, half-open
    /// start ownership (`start ≤ sample start < end`) for history.
    nonisolated static func samplePredicate(since: Date, until: Date?, options: HealthReadOptions) -> NSPredicate {
        options.ownsByStart
            ? HKQuery.predicateForSamples(withStart: since, end: until, options: .strictStartDate)
            : HKQuery.predicateForSamples(withStart: since, end: until)
    }

    func cancelActiveQueries() async {
        let cancellations = activeQueries.values
        activeQueries.removeAll()
        cancellations.forEach { $0() }
    }

    // Public entry point for the chunked re-sync: sleep is fetched ONCE for the
    // whole re-sync window instead of per day-chunk. Per-day chunking caused
    // earlier chunks to overwrite later chunks' sleep aggregates because each
    // chunk's 12h-overlap window saw a different subset of sleep sessions
    // (one chunk: full night; next chunk: only a nap). With a single window
    // covering the entire re-sync period, every session is grouped under its
    // wake-up date exactly once and the server upserts a complete value.
    func fetchSleepOnly(since: Date, until: Date? = nil) async throws -> HealthPayload {
        let sleep = try await fetchSleep(since: since, until: until)
        return HealthPayload(
            metrics: sleep.metrics,
            nightSleepCoverage: sleep.nightSleepCoverage,
            sleepPeriodCoverage: sleep.sleepPeriodCoverage,
            completedSleepEpisodes: sleep.completedSleepEpisodes
        )
    }

    // MARK: - Date formatting (actor-isolated — avoids calling @MainActor formatForServer)

    // Internal so same-module extensions in other files (WorkoutSync.swift) can
    // format dates without hopping to the @MainActor `formatForServer`.
    func serverDate(_ date: Date, in zone: TimeZone? = nil) -> String {
        var cal = Calendar(identifier: .gregorian)
        let tz = zone ?? TimeZone.current
        cal.timeZone = tz
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let offset = tz.secondsFromGMT(for: date)
        let sign = offset >= 0 ? "+" : "-"
        let h = abs(offset) / 3600
        let m = (abs(offset) % 3600) / 60
        return String(format: "%04d-%02d-%02d %02d:%02d:%02d %@%02d%02d",
                      c.year ?? 0, c.month ?? 0, c.day ?? 0,
                      c.hour ?? 0, c.minute ?? 0, c.second ?? 0, sign, h, m)
    }

    // MARK: - AVG metrics

    private func fetchAVGMetrics(since: Date, until: Date? = nil) async throws -> [MetricData] {
        try await fetchAVGMetrics(definitions: Self.avgMetrics, since: since, until: until)
    }

    private func fetchAVGMetrics(definitions: [MetricDef], since: Date, until: Date? = nil,
                                 options: HealthReadOptions = .regular) async throws -> [MetricData] {
        return try await withThrowingTaskGroup(of: MetricData?.self) { group in
            for def in definitions {
                group.addTask { try await self.fetchAVGMetric(def, since: since, until: until, options: options) }
            }
            var out: [MetricData] = []
            for try await item in group { if let item { out.append(item) } }
            return out
        }
    }

    // HKUnit.percent() returns a fraction (0.0–1.0). Server expects 0–100.
    private func scaledValue(_ q: HKQuantity, def: MetricDef) -> Double? {
        // doubleValue(for:) raises an Objective-C exception on an incompatible
        // unit, which aborts the app. Skip such samples instead.
        guard q.is(compatibleWith: def.unit) else { return nil }
        let v = q.doubleValue(for: def.unit)
        return def.unit == HKUnit.percent() ? v * 100.0 : v
    }

    private func fetchAVGMetric(_ def: MetricDef, since: Date, until: Date? = nil,
                                options: HealthReadOptions = .regular) async throws -> MetricData? {
        let pred = Self.samplePredicate(since: since, until: until, options: options)
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)

        let samples: [HKQuantitySample] = try await runQuery { completion in
            HKSampleQuery(
                sampleType: HKQuantityType(def.identifier),
                predicate: pred, limit: HKObjectQueryNoLimit, sortDescriptors: [sort]
            ) { _, raw, err in
                if let err { completion(.failure(err)); return }
                completion(.success((raw as? [HKQuantitySample]) ?? []))
            }
        }

        guard !samples.isEmpty else { return nil }

        var sources: Set<MetricSource> = []
        let data: [MetricSample] = samples.compactMap { s in
            guard options.owns(s.startDate, since: since, until: until),
                  let val = self.scaledValue(s.quantity, def: def) else { return nil }
            if let device = MetricSource(s.sourceRevision) { sources.insert(device) }
            let src  = s.sourceRevision.source.name
            let date = serverDate(s.startDate, in: options.zone)
            return def.useAvgField
                ? .avg(date: date, value: val, source: src)
                : .qty(date: date, value: val, source: src)
        }
        guard !data.isEmpty else { return nil }
        return MetricData(name: def.name, units: def.serverUnits, data: data, sources: sources)
    }

    // MARK: - SUM metrics (hourly)

    private func fetchSUMMetrics(since: Date, until: Date? = nil) async throws -> [MetricData] {
        try await fetchSUMMetrics(definitions: Self.sumMetrics, since: since, until: until)
    }

    private func fetchSUMMetrics(definitions: [MetricDef], since: Date, until: Date? = nil,
                                 options: HealthReadOptions = .regular) async throws -> [MetricData] {
        return try await withThrowingTaskGroup(of: MetricData?.self) { group in
            for def in definitions {
                group.addTask { try await self.fetchSUMMetric(def, since: since, until: until, options: options) }
            }
            var out: [MetricData] = []
            for try await item in group { if let item { out.append(item) } }
            return out
        }
    }

    private func fetchSUMMetric(_ def: MetricDef, since: Date, until: Date? = nil,
                                options: HealthReadOptions = .regular) async throws -> MetricData? {
        var cal = Calendar.current
        cal.timeZone = options.zone
        let anchor = cal.date(
            from: cal.dateComponents([.year, .month, .day, .hour], from: since)
        ) ?? since
        // Retain the complete first bucket when a retry begins mid-hour.
        let pred = HKQuery.predicateForSamples(withStart: anchor, end: until)
        let endDate = until ?? Date()
        let unit = def.unit

        // Hour buckets as HealthKit's statistics see them (one source per
        // hour, Watch first, then iPhone). Collected inside the nonisolated
        // closure as plain values — no HealthKit types, no formatForServer.
        let buckets: [SummedSampleDedup.Bucket]? = try await runQuery { completion in
            let q = HKStatisticsCollectionQuery(
                quantityType: HKQuantityType(def.identifier),
                quantitySamplePredicate: pred,
                options: [.cumulativeSum, .separateBySource],
                anchorDate: anchor,
                intervalComponents: DateComponents(hour: 1)
            )
            q.initialResultsHandler = { _, collection, err in
                if let err { completion(.failure(err)); return }
                guard let collection else { completion(.success(nil)); return }

                var buckets: [SummedSampleDedup.Bucket] = []
                var anyValue = false
                collection.enumerateStatistics(from: anchor, to: endDate) { stats, _ in
                    let sources = stats.sources ?? []
                    let best = SummedSampleDedup.bestSourceIndex(sources.map(\.name)).map { sources[$0] }
                    let own = best.flatMap { stats.sumQuantity(for: $0) }
                    let qty = own ?? stats.sumQuantity()
                    let value = qty.flatMap { $0.is(compatibleWith: unit) ? $0.doubleValue(for: unit) : nil }
                    if value != nil { anyValue = true }
                    buckets.append(.init(start: stats.startDate, end: stats.endDate,
                                         sourceName: best?.name, sourceBundle: best?.bundleIdentifier,
                                         value: value, isMergedSum: own == nil))
                }
                completion(.success(anyValue ? buckets : nil))
            }
            return q
        }

        guard let buckets else { return nil }

        // Same-source duplicates: the samples of the same window, so the
        // extra copies HealthKit summed can be taken back out of their hours.
        // Read only when the hours hold data; bounded by the read window
        // (≤ 30 days in history, the sync delta otherwise).
        // The same samples name the devices, which the statistics do not.
        let samples: [SummedSampleDedup.Sample] = try await runQuery { completion in
            HKSampleQuery(
                sampleType: HKQuantityType(def.identifier),
                predicate: pred, limit: HKObjectQueryNoLimit, sortDescriptors: nil
            ) { _, raw, err in
                if let err { completion(.failure(err)); return }
                let out: [SummedSampleDedup.Sample] = (raw ?? []).compactMap { obj in
                    guard let s = obj as? HKQuantitySample, s.quantity.is(compatibleWith: unit) else { return nil }
                    return .init(uuid: s.uuid.uuidString,
                                 sourceBundle: s.sourceRevision.source.bundleIdentifier,
                                 start: s.startDate, end: s.endDate,
                                 value: s.quantity.doubleValue(for: unit),
                                 device: MetricSource(s.sourceRevision))
                }
                completion(.success(out))
            }
        }

        let rawPoints = SummedSampleDedup.points(buckets: buckets, samples: samples)
        // Format dates in actor-isolated context, after the await. In history
        // mode a bucket belongs to the chunk containing its hour start (the
        // predicate stays an overlap one, so every bucket sees all its samples).
        let owned = rawPoints.filter { options.ownsBucket($0.date, since: since, until: until) }
        let sentHours = Set(owned.map(\.date))
        let sources = SummedSampleDedup.devices(buckets: buckets.filter { sentHours.contains($0.start) }, samples: samples)
        let data = owned
            .map { p in MetricSample.qty(date: serverDate(p.date, in: options.zone), value: p.value, source: p.source) }
        guard !data.isEmpty else { return nil }
        return MetricData(name: def.name, units: def.serverUnits, data: data, sources: sources)
    }

    // MARK: - Category events

    private func fetchCategoryEvents(since: Date, until: Date? = nil) async throws -> [MetricData] {
        try await fetchCategoryEvents(definitions: Self.categoryEvents, since: since, until: until)
    }

    private func fetchCategoryEvents(definitions: [CategoryEventDef], since: Date, until: Date? = nil,
                                     options: HealthReadOptions = .regular) async throws -> [MetricData] {
        return try await withThrowingTaskGroup(of: [MetricData].self) { group in
            for def in definitions {
                group.addTask { try await self.fetchCategoryEvent(def, since: since, until: until, options: options) }
            }
            var out: [MetricData] = []
            for try await items in group { out += items }
            return out
        }
    }

    private struct CategoryRaw: Sendable {
        let value: Int; let start: Date; let end: Date; let source: String; let cycleStarted: Bool
        let device: MetricSource?
    }

    private func fetchCategoryEvent(_ def: CategoryEventDef, since: Date, until: Date? = nil,
                                    options: HealthReadOptions = .regular) async throws -> [MetricData] {
        guard let sampleType = HKObjectType.categoryType(forIdentifier: HKCategoryTypeIdentifier(rawValue: def.identifierRaw)) else {
            return []
        }
        let pred = Self.samplePredicate(since: since, until: until, options: options)
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)

        let samples: [CategoryRaw] = try await runQuery { completion in
            HKSampleQuery(
                sampleType: sampleType,
                predicate: pred, limit: HKObjectQueryNoLimit, sortDescriptors: [sort]
            ) { _, raw, err in
                if let err { completion(.failure(err)); return }
                let mapped = ((raw as? [HKCategorySample]) ?? []).map {
                    CategoryRaw(value: $0.value, start: $0.startDate, end: $0.endDate,
                                source: $0.sourceRevision.source.name,
                                cycleStarted: def.cycleStartFlag(in: $0.metadata),
                                device: MetricSource($0.sourceRevision))
                }
                completion(.success(mapped))
            }
        }

        guard !samples.isEmpty else { return [] }

        var order: [String] = []
        var units: [String: String] = [:]
        var grouped: [String: [MetricSample]] = [:]
        for s in samples where options.owns(s.start, since: since, until: until) {
            for point in def.points(rawValue: s.value, start: s.start, end: s.end, cycleStarted: s.cycleStarted) {
                if grouped[point.name] == nil { order.append(point.name); units[point.name] = point.units }
                grouped[point.name, default: []].append(
                    .qty(date: serverDate(s.start, in: options.zone), value: point.value, source: s.source)
                )
            }
        }
        let sources = Set(samples.filter { options.owns($0.start, since: since, until: until) }.compactMap(\.device))
        return order.compactMap { name in
            grouped[name].map { MetricData(name: name, units: units[name] ?? "count", data: $0, sources: sources) }
        }
    }

    // MARK: - State of Mind

    private func fetchStateOfMind(definitions: [StateOfMindDef], since: Date, until: Date? = nil,
                                  options: HealthReadOptions = .regular) async throws -> [MetricData] {
        let pred = Self.samplePredicate(since: since, until: until, options: options)
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
        let readings: [StateOfMindReading] = try await runQuery { completion in
            HKSampleQuery(
                sampleType: HKSampleType.stateOfMindType(),
                predicate: pred, limit: HKObjectQueryNoLimit, sortDescriptors: [sort]
            ) { _, raw, err in
                if let err { completion(.failure(err)); return }
                let mapped: [StateOfMindReading] = ((raw as? [HKStateOfMind]) ?? []).map {
                    StateOfMindReading(
                        kind: $0.kind == .dailyMood ? .dailyMood : .momentaryEmotion,
                        valence: $0.valence,
                        date: $0.startDate,
                        source: $0.sourceRevision.source.name,
                        device: MetricSource($0.sourceRevision)
                    )
                }
                completion(.success(mapped))
            }
        }
        let owned = readings.filter { options.owns($0.date, since: since, until: until) }
        return StateOfMindDef.metrics(definitions: definitions, readings: owned) { self.serverDate($0, in: options.zone) }
    }

    // MARK: - Sleep

    nonisolated private struct SleepFetch: Sendable {
        let metrics: [MetricData]
        let nightSleepCoverage: [NightSleepCoverage]
        let sleepPeriodCoverage: [SleepPeriodCoverage]
        let completedSleepEpisodes: [CompletedSleepEpisode]
        let candidateCapture: SleepCandidateCapture?
    }

    /// Hours added on each side of a history chunk's read window. A session
    /// that wakes on an owned date is always fully inside it, so a chunk's
    /// published dates equal what one large read would produce (C11).
    nonisolated static let historySleepReadMargin: TimeInterval = 36 * 3600

    /// The HealthKit read window for sleep. Regular syncs look back at least
    /// 7 days; a history chunk (`publishWakeDates` set) reads its own
    /// interval extended by `historySleepReadMargin` on both sides.
    nonisolated static func sleepReadWindow(since: Date, until: Date?, now: Date,
                                            history: Bool) -> (start: Date, end: Date) {
        if history {
            let end = effectiveSleepQueryEnd(until: until.map { $0.addingTimeInterval(historySleepReadMargin) }, now: now)
            return (since.addingTimeInterval(-historySleepReadMargin), end)
        }
        // Always look back at least 7 days so any "live" sync (regular
        // foreground / background / HKObserverQuery wake) sees full sleep
        // sessions for recent nights, not just whatever sliver overlaps the
        // 24h incremental-sync window. A truncated 24h window catches only
        // the late-morning fragment of the previous night and ships
        // total=2.5h, which the server's UPSERT then locks in via the
        // inflation guard before the next chunked re-sync can correct it.
        // Sleep is low-volume (~1–10 samples/day), the extra fetch is free.
        // For long re-sync windows we still honour `since`.
        let sevenDaysAgo = now.addingTimeInterval(-7 * 24 * 3600)
        let twelveBefore = since.addingTimeInterval(-12 * 3600)
        // A full-resync may be asked for through today's nominal end-of-day.
        // HealthKit cannot have observed the future part of that interval, so
        // use the actual query time for both the predicate and attestation.
        return (min(twelveBefore, sevenDaysAgo), effectiveSleepQueryEnd(until: until, now: now))
    }

    private func fetchSleep(since: Date, until: Date? = nil,
                            candidateBundles: Set<String>? = nil,
                            emitEmptyPeriods: Bool = true,
                            publishWakeDates: ClosedRange<String>? = nil,
                            timeZone: TimeZone? = nil) async throws -> SleepFetch {
        let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis)!
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
        func read(_ start: Date, _ end: Date) async throws -> [HKCategorySample] {
            let pred = HKQuery.predicateForSamples(withStart: start, end: end)
            return try await runQuery { completion in
                HKSampleQuery(
                    sampleType: sleepType,
                    predicate: pred, limit: HKObjectQueryNoLimit, sortDescriptors: [sort]
                ) { _, raw, err in
                    if let err { completion(.failure(err)); return }
                    completion(.success((raw as? [HKCategorySample]) ?? []))
                }
            }
        }
        func record(_ sample: HKCategorySample) -> SleepSampleRecord {
            SleepSampleRecord(uuid: sample.uuid.uuidString, source: sample.sourceRevision.source.name,
                              value: sample.value, start: sample.startDate, end: sample.endDate)
        }
        let window: (start: Date, end: Date)
        let samples: [HKCategorySample]
        let records: [SleepSampleRecord]
        if publishWakeDates != nil {
            // History: widen the read until the sessions at both edges close,
            // so a chunk sees whole sessions like one large read would.
            var latest: [HKCategorySample] = []
            let widened = try await Self.readHistorySleepWindow(since: since, until: until ?? Date(), now: Date()) { start, end in
                latest = try await read(start, end)
                return latest.map(record)
            }
            window = (widened.start, widened.end)
            samples = latest
            records = widened.records
        } else {
            window = Self.sleepReadWindow(since: since, until: until, now: Date(), history: false)
            samples = try await read(window.start, window.end)
            records = samples.map(record)
        }
        let candidateCapture = candidateBundles.map {
            Self.captureSleepCandidates(samples, from: window.start, to: window.end, verifiedBundles: $0)
        }
        var calendar = Calendar.current
        if let timeZone { calendar.timeZone = timeZone }
        let build = Self.buildSleep(records: records, windowStart: window.start, queryEnd: window.end,
                                    calendar: calendar, emitEmptyPeriods: emitEmptyPeriods,
                                    publishWakeDates: publishWakeDates)
        let sources = Set(samples.compactMap { MetricSource($0.sourceRevision) })
        return SleepFetch(metrics: build.metrics.map {
                              MetricData(name: $0.name, units: $0.units, data: $0.data, sources: sources)
                          }, nightSleepCoverage: build.nightSleepCoverage,
                          sleepPeriodCoverage: build.sleepPeriodCoverage,
                          completedSleepEpisodes: build.completedSleepEpisodes,
                          candidateCapture: candidateCapture)
    }

    /// Same-source sleep fragments at most this far apart form one session.
    nonisolated static let sleepSessionGap: TimeInterval = 30 * 60
    /// The furthest a history sleep read is widened beyond its chunk.
    nonisolated static let historySleepReadCap: TimeInterval = 7 * 86400

    /// Whether a session may continue past either edge of a read window:
    /// some fragment lies within the session gap of that edge.
    nonisolated static func historySleepEdgesOpen(_ records: [SleepSampleRecord], start: Date,
                                                  end: Date) -> (start: Bool, end: Bool) {
        (records.contains { $0.start.timeIntervalSince(start) <= sleepSessionGap },
         records.contains { end.timeIntervalSince($0.end) <= sleepSessionGap })
    }

    /// The history sleep read: starts with the chunk widened by the margin
    /// and keeps widening an open edge by the margin until the session there
    /// closes, the read reaches now, or the cap is hit.
    nonisolated static func readHistorySleepWindow(
        since: Date, until: Date, now: Date,
        fetch: (Date, Date) async throws -> [SleepSampleRecord]
    ) async throws -> (start: Date, end: Date, records: [SleepSampleRecord]) {
        let initial = sleepReadWindow(since: since, until: until, now: now, history: true)
        var start = initial.start, end = initial.end
        let floor = since.addingTimeInterval(-historySleepReadCap)
        let ceiling = effectiveSleepQueryEnd(until: until.addingTimeInterval(historySleepReadCap), now: now)
        while true {
            let records = try await fetch(start, end)
            let open = historySleepEdgesOpen(records, start: start, end: end)
            var widened = false
            if open.start, start > floor {
                start = max(floor, start.addingTimeInterval(-historySleepReadMargin)); widened = true
            }
            if open.end, end < ceiling {
                end = min(ceiling, end.addingTimeInterval(historySleepReadMargin)); widened = true
            }
            if !widened { return (start, end, records) }
        }
    }

    /// Pure sleep aggregation over the samples of one read window, so the
    /// history contract (empty periods, wake-date ownership) is testable
    /// without HealthKit. `samples` must be every sample that intersects
    /// `[windowStart, queryEnd]`, in HealthKit start-date order.
    /// - Parameters:
    ///   - emitEmptyPeriods: false suppresses both empty-period paths.
    ///   - publishWakeDates: when set, only these wake dates (`yyyy-MM-dd`)
    ///     are emitted for every result type.
    nonisolated static func buildSleep(records samples: [SleepSampleRecord], windowStart sleepWindowStart: Date,
                                       queryEnd: Date, calendar: Calendar,
                                       emitEmptyPeriods: Bool = true,
                                       publishWakeDates: ClosedRange<String>? = nil) -> SleepBuild {
        struct NightKey: Hashable, Sendable { let source: String; let date: String }
        struct SleepInterval: Sendable {
            var start: Date
            var end: Date
        }
        struct PeriodWindow: Sendable {
            let wakeDate: String
            let start: Date
            let end: Date
        }
        struct PeriodSourceKey: Hashable, Sendable {
            let wakeDate: String
            let source: String
        }
        // Plain tuple — avoids @MainActor contamination that affects SleepPhases when used in this file
        typealias Accum = (deep: Double, rem: Double, core: Double, awake: Double, total: Double)

        func serverDate(_ date: Date) -> String { formatForServer(date, in: calendar.timeZone) }
        // History chunks read an extended window but publish only the wake
        // dates they own, so the union of chunks equals one large read.
        func owns(_ wakeDate: String) -> Bool { publishWakeDates?.contains(String(wakeDate.prefix(10))) ?? true }

        var grouped: [NightKey: Accum] = [:]
        let cal = calendar
        let iso8601 = ISO8601DateFormatter()
        let periodWindows = Self.completeSleepPeriodWindows(
            queryStart: sleepWindowStart,
            queryEnd: queryEnd,
            calendar: cal
        ).map { window in
            PeriodWindow(
                wakeDate: String(serverDate(window.wakeDay).prefix(10)),
                start: window.start,
                end: window.end
            )
        }

        func generation(for period: PeriodWindow, source: String?, intervals: [SleepInterval]) -> String {
            let material = ([
                "sleep-period-v1", period.wakeDate,
                iso8601.string(from: period.start), iso8601.string(from: period.end),
                source ?? "no-asleep-episode",
            ] + intervals.map { "\(iso8601.string(from: $0.start))|\(iso8601.string(from: $0.end))" })
                .joined(separator: "\u{1f}")
            let digest = SHA256.hash(data: Data(material.utf8))
                .map { String(format: "%02x", $0) }
                .joined()
            return "healthkit-sleep-period-v1:\(digest)"
        }

        // A complete empty period is first-class evidence: it means the
        // adapter actually read that noon-to-noon window and found no asleep
        // samples. It must be uploaded even though it creates no MetricData.
        guard !samples.isEmpty else {
            // History mode never sends empty periods: a fresh empty
            // attestation replaces a useful stored period and its episodes.
            guard emitEmptyPeriods else { return SleepBuild(metrics: [], nightSleepCoverage: [],
                                                            sleepPeriodCoverage: [], completedSleepEpisodes: []) }
            let coverage = periodWindows.filter { owns($0.wakeDate) }.map { period in
                SleepPeriodCoverage(
                    wakeDate: period.wakeDate,
                    sourceEpoch: "health-sync-ios-v1",
                    captureCompleteness: "complete",
                    syncGeneration: generation(for: period, source: nil, intervals: []),
                    coveredIntervalStart: iso8601.string(from: period.start),
                    coveredIntervalEnd: iso8601.string(from: period.end)
                )
            }
            return SleepBuild(
                metrics: [], nightSleepCoverage: [],
                sleepPeriodCoverage: coverage, completedSleepEpisodes: []
            )
        }

        // Group samples into "sessions" first, then assign a NightKey to each
        // session based on the LAST asleep-* fragment's wake-up date — that's
        // how Apple Health UI reports sleep ("4h on May 3" means woke up on
        // May 3, regardless of when the night started). Naive grouping by
        // each fragment's `endDate.startOfDay` splits a single night across
        // two days when fragments cross midnight (e.g. asleepCore ending
        // 23:55 → date 04-26; asleepREM ending 00:30 → date 04-27).
        //
        // Session = consecutive samples from the same source whose gap
        // ≤ 30 min. Inactivity longer than that = different session.
        let sortedBySource = samples.sorted {
            if $0.source == $1.source {
                return $0.start < $1.start
            }
            return $0.source < $1.source
        }

        struct Session {
            let source: String
            var samples: [SleepSampleRecord]
            var lastAsleepEnd: Date? // wake-up moment for date assignment
            var stageEnd: Date?      // latest end of a deep/REM/core sample
            var coarseEnd: Date?     // latest end of an unspecified sample
            var hours: [Double] = [] // counted hours, parallel to `samples`

            init(_ first: SleepSampleRecord) {
                source = first.source
                samples = []
                append(first)
            }

            mutating func append(_ s: SleepSampleRecord) {
                samples.append(s)
                guard HealthKitManager.isAsleepValue(s.value) else { return }
                lastAsleepEnd = max(lastAsleepEnd ?? s.end, s.end)
                if HealthKitManager.isStageValue(s.value) {
                    stageEnd = max(stageEnd ?? s.end, s.end)
                } else {
                    coarseEnd = max(coarseEnd ?? s.end, s.end)
                }
            }

            /// Samples arrive by start, so a short one nested in a longer one
            /// must not end the session early: that would report the rest of
            /// the same sleep as a nap. A coarse sample bridges only coarse
            /// ones, so stage blocks under one overlay keep their boundaries.
            func continues(with s: SleepSampleRecord) -> Bool {
                var end = samples.last!.end
                if let stageEnd { end = max(end, stageEnd) }
                if HealthKitManager.isCoarse(s.value), let coarseEnd { end = max(end, coarseEnd) }
                return s.start.timeIntervalSince(end) <= HealthKitManager.sleepSessionGap
            }

            var hasSpecificStages: Bool { stageEnd != nil }
        }
        var sessions: [Session] = []

        for s in sortedBySource {
            if let last = sessions.last, last.source == s.source, last.continues(with: s) {
                sessions[sessions.count - 1].append(s)
            } else {
                sessions.append(Session(s))
            }
        }

        // Duplicate or overlapping samples of one source must not add up:
        // every moment counts once. The coarse layer of a staged session is
        // left out, as in the segments below.
        var sessionsBySource: [String: [Int]] = [:]
        for index in sessions.indices { sessionsBySource[sessions[index].source, default: []].append(index) }
        for indices in sessionsBySource.values {
            let counted = countedSleepHours(indices.map { index in
                let session = sessions[index]
                return session.samples.map { session.hasSpecificStages && isCoarse($0.value) ? nil : $0 }
            })
            for (index, hours) in zip(indices, counted) { sessions[index].hours = hours }
        }

        // The balance model needs one source-selected set of asleep intervals
        // per complete noon-to-noon period. Build candidates from the same
        // sessions as the legacy aggregates, applying the identical
        // coarse-vs-fine overlap rule first, then clip fragments at each
        // period boundary. This makes episodes safe to replace atomically on
        // the server and prevents a nap crossing noon from leaking out of its
        // accounting period.
        var periodIntervals: [PeriodSourceKey: [SleepInterval]] = [:]
        for session in sessions {
            let hasSpecificStages = session.hasSpecificStages
            for sample in session.samples {
                let raw = HKCategoryValueSleepAnalysis(rawValue: sample.value)
                guard isAsleepValue(sample.value),
                      !(hasSpecificStages && raw == .asleepUnspecified) else {
                    continue
                }
                for period in periodWindows {
                    let start = max(sample.start, period.start)
                    let end = min(sample.end, period.end)
                    guard end > start else { continue }
                    periodIntervals[PeriodSourceKey(wakeDate: period.wakeDate, source: session.source), default: []]
                        .append(SleepInterval(start: start, end: end))
                }
            }
        }

        func mergedIntervals(_ raw: [SleepInterval]) -> [SleepInterval] {
            let sorted = raw.sorted { $0.start < $1.start }
            var merged: [SleepInterval] = []
            for interval in sorted {
                guard var last = merged.last else {
                    merged.append(interval)
                    continue
                }
                if interval.start <= last.end {
                    last.end = max(last.end, interval.end)
                    merged[merged.count - 1] = last
                } else {
                    merged.append(interval)
                }
            }
            return merged
        }

        func sourceRank(_ source: String) -> Int {
            if isAppleWatch(source) { return 3 }
            if source.localizedCaseInsensitiveContains("iPhone") { return 2 }
            if source.localizedCaseInsensitiveContains("Ring") { return 1 }
            return 0
        }

        struct SelectedPeriodSleep {
            let source: String
            let intervals: [SleepInterval]
            let duration: TimeInterval
        }

        let selectedPeriodSleep: [String: SelectedPeriodSleep] = Dictionary(
            uniqueKeysWithValues: periodWindows.compactMap { period in
                let candidates = periodIntervals.compactMap { key, raw -> SelectedPeriodSleep? in
                    guard key.wakeDate == period.wakeDate else { return nil }
                    let intervals = mergedIntervals(raw)
                    let duration = intervals.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
                    guard duration > 0 else { return nil }
                    return SelectedPeriodSleep(source: key.source, intervals: intervals, duration: duration)
                }
                guard let selected = candidates.max(by: { lhs, rhs in
                    if lhs.duration != rhs.duration { return lhs.duration < rhs.duration }
                    if sourceRank(lhs.source) != sourceRank(rhs.source) {
                        return sourceRank(lhs.source) < sourceRank(rhs.source)
                    }
                    return lhs.source > rhs.source
                }) else {
                    return nil
                }
                return (period.wakeDate, selected)
            }
        )

        // Per-session asleep duration (asleep* fragments, no awake/inBed) so
        // we can classify and split into main vs nap below. It uses the same
        // counted hours as the aggregate loop, so main + nap equals total.
        func asleepHours(_ session: Session) -> Double {
            zip(session.samples, session.hours).reduce(into: 0.0) { acc, pair in
                if isAsleepValue(pair.0.value) { acc += pair.1 }
            }
        }

        // HealthKit has no irreversible "night closed" event. This stable
        // adapter generation identifies the exact source fragments observed
        // for a main session, so a repeat sync does not reopen an unchanged
        // canonical night while a late vendor correction does.
        func coverageGeneration(for session: Session) -> String {
            let material = session.samples
                .sorted { $0.uuid < $1.uuid }
                .map { sample in
                    "\(sample.uuid)|\(sample.start.timeIntervalSince1970)|\(sample.end.timeIntervalSince1970)|\(sample.value)"
                }
                .joined(separator: "\u{1f}")
            let digest = SHA256.hash(data: Data(material.utf8))
                .map { String(format: "%02x", $0) }
                .joined()
            return "healthkit-sleep-v1:\(digest)"
        }

        // Group sessions by (source, wake-up date) to classify within each day.
        // Within a (source, day) the LONGEST asleep session is "main"; every
        // other session is a "nap". Apple's own UI uses Sleep Schedule
        // configuration to pick the main block, but HealthKit doesn't expose
        // that flag, so longest-wins is the most robust public-API heuristic.
        // No minimum threshold: even a 2h "main" night is still classified as
        // main if it's the only or longest sleep that day — better than
        // hiding it. Naps are everything else.
        struct DayKey: Hashable {
            let source: String
            let date: String
            let wakeDay: Date
        }
        var sessionsByDay: [DayKey: [Session]] = [:]
        for session in sessions {
            let wakeMoment = session.lastAsleepEnd ?? session.samples.last!.end
            let day = cal.startOfDay(for: wakeMoment)
            let dk = DayKey(source: session.source, date: serverDate(day), wakeDay: day)
            sessionsByDay[dk, default: []].append(session)
        }

        // Build the legacy phase aggregate per NightKey (sum of all sessions —
        // unchanged, preserves backward-compatible sleep_total / sleep_deep / …)
        // AND the new main_total / nap_total per (source, day).
        var mainTotals: [DayKey: Double] = [:]
        var napTotals:  [DayKey: Double] = [:]
		var mainGenerations: [DayKey: String] = [:]

        // Preserve source and timestamp for the server's awake-window,
        // overnight RHR baseline, and hourly stress calculations.
        var perSegmentByPhase: [String: [(source: String, wakeDate: String, sample: SleepSampleRecord)]] = [
            "sleep_deep":        [],
            "sleep_rem":         [],
            "sleep_core":        [],
            "sleep_unspecified": [],
            "sleep_awake":       [],
        ]

        for (dk, dailySessions) in sessionsByDay {
            // Identify main = the session with the largest asleep duration.
            let durations = dailySessions.map { asleepHours($0) }
            let maxDuration = durations.max() ?? 0
            let mainIndex = durations.firstIndex(of: maxDuration) ?? 0
            let withDurations = zip(dailySessions, durations)
            let key = NightKey(source: dk.source, date: dk.date)

            var p = grouped[key] ?? (deep: 0, rem: 0, core: 0, awake: 0, total: 0)
            var mainHrs = 0.0
            var napHrs  = 0.0

            for (i, (session, asleepHrs)) in withDurations.enumerated() {
                let isMain = (i == mainIndex && asleepHrs > 0)
                // Apple Watch on iOS 26 emits sleep samples in two
                // concurrent layers for the same wall-clock time:
                //
                //   1. A coarse `.asleepUnspecified` (or legacy
                //      `.asleepUnspecified`) covering the whole sleep block —
                //      what older apps relied on.
                //   2. Fine-grained `.asleepCore` / `.asleepREM` /
                //      `.asleepDeep` segments breaking that block
                //      into the stage timeline that Health.app shows.
                //
                // Counting both double-bills core: a single 8h night
                // ends up as 8h "unspecified" + 6h core + 1h REM +
                // 1h deep ≈ 16h total. Detect the specific-stage
                // markers per session; when present, skip the
                // coarse layer to avoid the overlap. When only the
                // coarse layer exists (older watch, RingConn, iPhone
                // Sleep Schedule estimates) we keep using it so
                // those sources don't silently zero out.
                let hasSpecificStages = session.hasSpecificStages
                for (s, hrs) in zip(session.samples, session.hours) {
                    switch HKCategoryValueSleepAnalysis(rawValue: s.value) {
                    case .asleepDeep:               p.deep += hrs; p.total += hrs
                    case .asleepREM:                p.rem  += hrs; p.total += hrs
                    case .asleepCore:               p.core += hrs; p.total += hrs
                    case .asleepUnspecified:
                        if !hasSpecificStages {
                            // Source has no per-stage data — the hours
                            // contribute to `total` (so bank/score still
                            // sees a sleep_total) but NOT to any
                            // phase field. The dedicated per-segment
                            // sleep_unspecified emission below carries
                            // the duration to the server, which on v2.3+
                            // stores it as its own metric (NOT folded
                            // into sleep_core). See `sleepPhaseName`.
                            p.total += hrs
                        }
                    case .awake:                    p.awake += hrs
                    case .inBed, .none, .some(_):   break
                    }
                    // Per-segment emission for the server's v2.2
                    // hourly window — same overlap guard as the
                    // aggregate so per-stage rows on disk don't
                    // double-count either.
                    let raw = HKCategoryValueSleepAnalysis(rawValue: s.value)
                    let skipCoarseOverlap = hasSpecificStages &&
                        raw == .asleepUnspecified
                    if !skipCoarseOverlap, let phase = Self.sleepPhaseName(for: s.value) {
                        perSegmentByPhase[phase]?.append((source: dk.source, wakeDate: String(dk.date.prefix(10)), sample: s))
                    }
                }
                if isMain {
                    mainHrs += asleepHrs
                    mainGenerations[dk] = coverageGeneration(for: session)
                } else {
                    napHrs += asleepHrs
                }
            }
            grouped[key] = p
            mainTotals[dk] = mainHrs
            napTotals[dk]  = napHrs
        }

        // Date, then source: a stable order keeps repeated history requests
        // byte-identical when several sources share a wake date.
        let sleepAnalysisData = grouped
            .filter { owns($0.key.date) }
            .sorted { ($0.key.date, $0.key.source) < ($1.key.date, $1.key.source) }
            .map { (key, p) -> MetricSample in
                .sleep(date: key.date, deep: p.deep, rem: p.rem,
                       core: p.core, awake: p.awake, total: p.total, source: key.source)
            }

        let emittedMainTotals = mainTotals
            .filter { owns($0.key.date) }
            .sorted { ($0.key.date, $0.key.source) < ($1.key.date, $1.key.source) }
        let mainData = emittedMainTotals
            .map { dk, hrs in
                MetricSample.qty(date: dk.date, value: hrs, source: dk.source)
            }

        // A night is "complete" only when this query covered its whole fixed
        // observation window: noon before the wake date through noon after it.
        // Today therefore remains partial during the morning even if the watch
        // has already produced a sleep total. Finality is still server-owned
        // and happens later; this is only a truthful statement about query
        // coverage, not an assertion that HealthKit can never revise data.
        func wakeDateOnly(_ date: String) -> String { String(date.prefix(10)) }
        let nightSleepCoverage = emittedMainTotals.compactMap { dk, _ -> NightSleepCoverage? in
            guard let window = Self.nightCoverageWindow(for: dk.wakeDay, calendar: cal),
                  let generation = mainGenerations[dk] else { return nil }
            return NightSleepCoverage(
                wakeDate: wakeDateOnly(dk.date),
                metricDate: dk.date,
                source: dk.source,
                sourceEpoch: "health-sync-ios-v1",
                captureCompleteness: sleepWindowStart <= window.start && queryEnd >= window.end ? "complete" : "partial",
                syncGeneration: generation,
                coveredIntervalStart: iso8601.string(from: window.start),
                coveredIntervalEnd: iso8601.string(from: window.end)
            )
        }

        // Two paths can produce an empty period: a request with no samples
        // (above) and a period without selected asleep intervals inside a
        // non-empty window (here, e.g. a day with only inBed/awake).
        let publishedPeriods = periodWindows.filter { owns($0.wakeDate) }
        let sleepPeriodCoverage = publishedPeriods.compactMap { period -> SleepPeriodCoverage? in
            let selected = selectedPeriodSleep[period.wakeDate]
            if selected == nil && !emitEmptyPeriods { return nil }
            return SleepPeriodCoverage(
                wakeDate: period.wakeDate,
                sourceEpoch: "health-sync-ios-v1",
                captureCompleteness: "complete",
                syncGeneration: generation(
                    for: period,
                    source: selected?.source,
                    intervals: selected?.intervals ?? []
                ),
                coveredIntervalStart: iso8601.string(from: period.start),
                coveredIntervalEnd: iso8601.string(from: period.end)
            )
        }
        let completedSleepEpisodes = publishedPeriods.flatMap { period -> [CompletedSleepEpisode] in
            guard let selected = selectedPeriodSleep[period.wakeDate] else { return [] }
            let periodGeneration = generation(
                for: period, source: selected.source, intervals: selected.intervals
            )
            return selected.intervals.map { interval in
                CompletedSleepEpisode(
                    wakeDate: period.wakeDate,
                    start: iso8601.string(from: interval.start),
                    end: iso8601.string(from: interval.end),
                    source: selected.source,
                    sourceEpoch: "health-sync-ios-v1",
                    syncGeneration: periodGeneration
                )
            }
        }
        let napData = napTotals
            .filter { owns($0.key.date) }
            .sorted { ($0.key.date, $0.key.source) < ($1.key.date, $1.key.source) }
            .map { dk, hrs in
                MetricSample.qty(date: dk.date, value: hrs, source: dk.source)
            }

        // Per-segment payloads — one MetricSample.qty per HKCategorySample.
        func buildSegmentData(_ phase: String) -> [MetricSample] {
            (perSegmentByPhase[phase] ?? [])
                .filter { owns($0.wakeDate) }
                .sorted { ($0.sample.start, $0.source, $0.sample.uuid) < ($1.sample.start, $1.source, $1.sample.uuid) }
                .map { entry -> MetricSample in
                    let hrs = entry.sample.end.timeIntervalSince(entry.sample.start) / 3600.0
                    return MetricSample.qty(
                        date: formatForServer(entry.sample.start, in: calendar.timeZone),
                        value: hrs,
                        source: entry.source
                    )
                }
        }
        let deepSeg        = buildSegmentData("sleep_deep")
        let remSeg         = buildSegmentData("sleep_rem")
        let coreSeg        = buildSegmentData("sleep_core")
        let unspecifiedSeg = buildSegmentData("sleep_unspecified")
        let awakeSeg       = buildSegmentData("sleep_awake")

        // Use names WITHOUT the `sleep_` prefix so the server-side guards on
        // `sleep_%` (zero-overwrite, ≥1.3× inflation, ≥50% deflation) don't
        // get triggered by legitimate intra-day growth — e.g. nap_total of
        // 0h → 1h → 2.5h as the user takes another nap; or night_sleep_total
        // climbing from 1h to 7h as more of the watch's sleep classifier
        // output trickles in throughout the morning.
        //
        // The per-segment sleep_deep/rem/core/awake entries DO use the
        // `sleep_` prefix and so DO hit the server inflation guards. That is
        // intentional: each per-segment row has a unique timestamped `date`
        // (e.g. "2026-05-12 04:20 +0200"), so UPSERT-by-(name,date,source)
        // never overwrites — the inflation guard only triggers on the same
        // (name,date) pair growing/shrinking, which is what we want for
        // multi-source nightly aggregates but not a concern for per-second
        // start-timestamped fragments.
        return SleepBuild(metrics: [
            MetricData(name: "sleep_analysis",   units: "hr", data: sleepAnalysisData),
            MetricData(name: "night_sleep_total", units: "hr", data: mainData),
            MetricData(name: "nap_total",        units: "hr", data: napData),
            MetricData(name: "sleep_deep",        units: "hr", data: deepSeg),
            MetricData(name: "sleep_rem",         units: "hr", data: remSeg),
            MetricData(name: "sleep_core",        units: "hr", data: coreSeg),
            // v2.3: coarse asleep time from sources without stage
            // tracking. Top-level metric per the server contract — not
            // part of the `sleep_analysis` payload expansion (which
            // stays at 5 fields: deep/rem/core/awake/total).
            MetricData(name: "sleep_unspecified", units: "hr", data: unspecifiedSeg),
            MetricData(name: "sleep_awake",       units: "hr", data: awakeSeg),
        ],
        nightSleepCoverage: nightSleepCoverage,
        sleepPeriodCoverage: sleepPeriodCoverage,
        completedSleepEpisodes: completedSleepEpisodes)
    }


    private nonisolated static func captureSleepCandidates(
        _ samples: [HKCategorySample], from start: Date, to end: Date, verifiedBundles: Set<String>
    ) -> SleepCandidateCapture {
        var unverified = Set<String>()
        var rejected = Set<String>()
        var firstParty = Set<String>()
        let grouped = Dictionary(grouping: samples, by: { $0.sourceRevision.source.bundleIdentifier })
        let conflictingBundles = Set(grouped.compactMap { bundle, rows in
            let devices = Set(rows.compactMap { $0.device?.localIdentifier }.filter { !$0.isEmpty })
            return SleepCandidateCapture.isVerifiedBundle(bundle, listed: verifiedBundles) && devices.count > 1 ? bundle : nil
        })
        let intervals = samples.compactMap { sample -> SleepCandidateCapture.Sample? in
            let kind: SleepCandidateStage.Kind
            switch HKCategoryValueSleepAnalysis(rawValue: sample.value) {
            case .asleepCore: kind = .core
            case .asleepDeep: kind = .deep
            case .asleepREM: kind = .rem
            case .asleepUnspecified: kind = .asleepUnspecified
            case .awake: kind = .awake
            case .inBed: kind = .inBed
            default: return nil
            }
            guard sample.startDate < sample.endDate else { return nil }
            let source = sample.sourceRevision.source
            let bundle = source.bundleIdentifier
            let verifiedBundle = SleepCandidateCapture.isVerifiedBundle(bundle, listed: verifiedBundles)
            let device = verifiedBundle ? nil : sample.device?.localIdentifier
            guard !conflictingBundles.contains(bundle),
                  let sourceID = SleepCandidateCapture.sourceID(bundle: bundle, device: device,
                                                               verifiedBundleOnly: verifiedBundle) else {
                unverified.insert(bundle)
                rejected.insert(conflictingBundles.contains(bundle)
                    ? "\(bundle) (several devices)" : "\(bundle) (no device id)")
                return nil
            }
            if device == nil, SleepCandidateCapture.isFirstPartyBundle(bundle) { firstParty.insert(sourceID) }
            return .init(sourceID: sourceID, sourceName: source.name,
                         stage: .init(id: sample.uuid.uuidString.lowercased(), kind: kind,
                                      start: sample.startDate, end: sample.endDate),
                         zone: sample.metadata?[HKMetadataKeyTimeZone] as? String)
        }
        return .init(queryStart: start, queryEnd: end, samples: intervals,
                     ambiguousSourceCount: unverified.count, rejectedSources: Array(rejected),
                     firstPartySourceIDs: firstParty)
    }

    // These are static so coverage semantics remain independently testable
    // from HealthKit queries. The end is the actual query boundary, never a
    // caller-supplied future nominal end-of-day.
    nonisolated static func effectiveSleepQueryEnd(until: Date?, now: Date) -> Date {
        min(until ?? now, now)
    }

    // The coverage contract is local noon-to-noon. Calendar-day arithmetic
    // preserves 12:00 across DST changes; elapsed-hour arithmetic does not.
    nonisolated static func nightCoverageWindow(for wakeDay: Date, calendar: Calendar) -> (start: Date, end: Date)? {
        guard let end = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: wakeDay),
              let start = calendar.date(byAdding: .day, value: -1, to: end) else {
            return nil
        }
        return (start, end)
    }

    /// Lists only local noon-to-noon periods that are entirely inside the
    /// actual HealthKit query. This is deliberately independent of the
    /// returned samples: complete empty periods are evidence, while a partial
    /// period remains absent/unknown rather than being fabricated as zero.
    nonisolated static func completeSleepPeriodWindows(
        queryStart: Date,
        queryEnd: Date,
        calendar: Calendar
    ) -> [(wakeDay: Date, start: Date, end: Date)] {
        guard queryEnd > queryStart else { return [] }
        var day = calendar.startOfDay(for: queryStart)
        let lastDay = calendar.startOfDay(for: queryEnd)
        var result: [(wakeDay: Date, start: Date, end: Date)] = []
        while day <= lastDay {
            if let window = nightCoverageWindow(for: day, calendar: calendar),
               window.start >= queryStart,
               window.end <= queryEnd {
                result.append((wakeDay: day, start: window.start, end: window.end))
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return result
    }

    /// Maps an `HKCategoryValueSleepAnalysis` raw value to the server-side
    /// per-segment metric name. Returns nil for `.inBed` and unknown values —
    /// those are dropped from per-segment emission entirely. Pure, no
    /// HealthKit object construction — keeps the function trivially
    /// unit-testable via the `HKCategoryValueSleepAnalysis.<case>.rawValue`
    /// integer constants. Mirrors the classification in `fetchSleep`'s
    /// inner switch — the two MUST stay in lockstep.
    nonisolated static func sleepPhaseName(for rawValue: Int) -> String? {
        switch HKCategoryValueSleepAnalysis(rawValue: rawValue) {
        case .asleepDeep:                                           return "sleep_deep"
        case .asleepREM:                                            return "sleep_rem"
        case .asleepCore:                                           return "sleep_core"
        // Coarse "just asleep" markers from sources without stage
        // tracking (RingConn, iPhone Sleep Schedule, older Apple
        // Watch). Pre-v2.3 these were folded into sleep_core, which
        // corrupted the server's stages-stacked chart by mixing real
        // core with coarse totals. The v2.3 server (`health_dashboard`
        // PR #73) accepts `sleep_unspecified` as its own metric and
        // renders it as a 5th band; we route the coarse markers there
        // so sleep_core only carries real Core Sleep stage time.
        case .asleepUnspecified:                                    return "sleep_unspecified"
        case .awake:                                                return "sleep_awake"
        case .inBed, .none, .some(_):                               return nil
        }
    }

    // MARK: - Helpers

    nonisolated private static func isAppleWatch(_ source: String) -> Bool {
        source.localizedCaseInsensitiveContains("Ultra")       ||
        source.localizedCaseInsensitiveContains("Apple Watch") ||
        source.localizedCaseInsensitiveContains("Watch")
    }

    /// Hours each sample of one source contributes, so every moment counts
    /// once. Input and output are grouped by session; nil samples count as 0.
    ///
    /// Where samples overlap, the more specific label takes the moment:
    /// deep, then REM, then core, then awake, then unspecified. A stage beats
    /// awake, so a staged total equals the union of its stage segments; awake
    /// beats unspecified, which only says "asleep somewhere in here". With
    /// equal labels the earlier sample keeps the time. A sample that overlaps
    /// nothing keeps its exact duration.
    nonisolated static func countedSleepHours(_ sessions: [[SleepSampleRecord?]]) -> [[Double]] {
        struct Entry { let session: Int; let index: Int; let rank: Int; let start: Date; let end: Date }
        func rank(_ raw: Int) -> Int? {
            switch HKCategoryValueSleepAnalysis(rawValue: raw) {
            case .asleepDeep:        return 0
            case .asleepREM:         return 1
            case .asleepCore:        return 2
            case .awake:             return 3
            case .asleepUnspecified: return 4
            default:                 return nil // inBed says nothing about sleep
            }
        }
        var hours = sessions.map { [Double](repeating: 0, count: $0.count) }
        var entries: [Entry] = []
        for (i, samples) in sessions.enumerated() {
            for (k, sample) in samples.enumerated() {
                guard let sample, let rank = rank(sample.value), sample.end > sample.start else { continue }
                entries.append(Entry(session: i, index: k, rank: rank, start: sample.start, end: sample.end))
            }
        }
        entries.sort { ($0.start, $0.session, $0.index) < ($1.start, $1.session, $1.index) }

        func count(_ cluster: ArraySlice<Entry>) {
            var taken: [(start: Date, end: Date)] = []
            // Longer first at an equal start, so the result does not depend on
            // the order HealthKit returns such samples in.
            for entry in cluster.sorted(by: { ($0.rank, $0.start, $1.end) < ($1.rank, $1.start, $0.end) }) {
                var free = [(start: entry.start, end: entry.end)]
                for used in taken {
                    free = free.flatMap { part -> [(start: Date, end: Date)] in
                        guard used.start < part.end, used.end > part.start else { return [part] }
                        var rest: [(start: Date, end: Date)] = []
                        if part.start < used.start { rest.append((part.start, used.start)) }
                        if used.end < part.end { rest.append((used.end, part.end)) }
                        return rest
                    }
                }
                hours[entry.session][entry.index] = free.reduce(0.0) { $0 + $1.end.timeIntervalSince($1.start) / 3600.0 }
                taken += free
            }
        }
        // Only samples that really overlap are compared with each other.
        var first = entries.startIndex
        var clusterEnd = Date.distantPast
        for i in entries.indices {
            if entries[i].start >= clusterEnd, i > first {
                count(entries[first..<i])
                first = i
            }
            clusterEnd = max(clusterEnd, entries[i].end)
        }
        if first < entries.endIndex { count(entries[first...]) }
        return hours
    }

    /// True for the coarse "asleep, stage unknown" value.
    nonisolated private static func isCoarse(_ raw: Int) -> Bool {
        HKCategoryValueSleepAnalysis(rawValue: raw) == .asleepUnspecified
    }

    /// True for deep, REM and core.
    nonisolated private static func isStageValue(_ raw: Int) -> Bool {
        isAsleepValue(raw) && !isCoarse(raw)
    }

    /// True for HKCategoryValueSleepAnalysis values that represent actual
    /// sleep (any phase). Used to identify the "wake-up" boundary of a
    /// sleep session — the moment of the last asleep fragment, regardless
    /// of trailing awake/inBed records.
    nonisolated private static func isAsleepValue(_ raw: Int) -> Bool {
        switch HKCategoryValueSleepAnalysis(rawValue: raw) {
        case .asleepDeep, .asleepREM, .asleepCore, .asleepUnspecified:
            return true
        default:
            return false
        }
    }
}
