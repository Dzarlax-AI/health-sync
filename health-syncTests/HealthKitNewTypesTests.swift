import Foundation
import Testing
@testable import health_sync

@MainActor
struct HealthKitNewTypesTests {
    private let t0 = Date(timeIntervalSince1970: 1_000)

    private func def(_ name: String) throws -> CategoryEventDef {
        try #require(HealthKitIngress.categoryEvents.first { $0.name == name })
    }

    // MARK: Value-mode encoding

    @Test func valueModeMapsRawValueThroughTable() throws {
        let headache = try def("symptom_headache")
        // 0 = unspecified (present), 1 = not present, 2 mild, 3 moderate, 4 severe
        #expect(headache.points(rawValue: 0, start: t0, end: t0, cycleStarted: false)
                == [.init(name: "symptom_headache", units: "ordinal", value: 1)])
        #expect(headache.points(rawValue: 1, start: t0, end: t0, cycleStarted: false).first?.value == 0)
        #expect(headache.points(rawValue: 4, start: t0, end: t0, cycleStarted: false).first?.value == 3)
    }

    @Test func valueModeSkipsRawValueAbsentFromTable() throws {
        let ovulation = try def("ovulation_test_result")
        #expect(ovulation.points(rawValue: 3, start: t0, end: t0, cycleStarted: false).isEmpty)  // indeterminate
        #expect(ovulation.points(rawValue: 2, start: t0, end: t0, cycleStarted: false).first?.value == 2)
        let mood = try def("symptom_mood_changes")
        #expect(mood.points(rawValue: 3, start: t0, end: t0, cycleStarted: false).isEmpty)
    }

    // MARK: Cycle start

    @Test func menstrualFlowEmitsCycleStartOnlyWhenFlagged() throws {
        let flow = try def("menstrual_flow")
        let flagged = flow.points(rawValue: 3, start: t0, end: t0, cycleStarted: true)
        #expect(flagged == [.init(name: "menstrual_flow", units: "ordinal", value: 2),
                            .init(name: "menstrual_cycle_start", units: "count", value: 1)])
        let plain = flow.points(rawValue: 3, start: t0, end: t0, cycleStarted: false)
        #expect(plain.map(\.name) == ["menstrual_flow"])
        // A skipped flow value never emits a cycle start.
        #expect(flow.points(rawValue: 99, start: t0, end: t0, cycleStarted: true).isEmpty)
    }

    @Test func cycleStartFlagReadsBoolAndNSNumber() throws {
        let flow = try def("menstrual_flow")
        let key = try #require(flow.cycleStart?.metadataKey)
        #expect(flow.cycleStartFlag(in: [key: true]))
        #expect(flow.cycleStartFlag(in: [key: NSNumber(value: true)]))
        #expect(!flow.cycleStartFlag(in: [key: false]))
        #expect(!flow.cycleStartFlag(in: ["other": true]))
        #expect(!flow.cycleStartFlag(in: nil))
        #expect(!(try def("symptom_headache")).cycleStartFlag(in: ["HKMenstrualCycleStart": true]))
    }

    // MARK: Existing modes unchanged

    @Test func countAndDurationRowsKeepTheirEncoding() throws {
        let bleeding = try def("intermenstrual_bleeding")
        #expect(bleeding.points(rawValue: 0, start: t0, end: t0, cycleStarted: false)
                == [.init(name: "intermenstrual_bleeding", units: "count", value: 1)])
        let event = try def("high_heart_rate_event")
        #expect(event.points(rawValue: 0, start: t0, end: t0, cycleStarted: false).first?.units == "count")
        let mindful = try def("mindful_minutes")
        let points = mindful.points(rawValue: 0, start: t0, end: t0.addingTimeInterval(600), cycleStarted: false)
        #expect(points == [.init(name: "mindful_minutes", units: "min", value: 10)])
    }

    @Test func standHourSendsOnlyStoodHoursAsOne() throws {
        let stand = try def("apple_stand_hour")
        #expect(stand.points(rawValue: 0, start: t0, end: t0.addingTimeInterval(3600), cycleStarted: false)
                == [.init(name: "apple_stand_hour", units: "count", value: 1)])  // stood
        #expect(stand.points(rawValue: 1, start: t0, end: t0.addingTimeInterval(3600), cycleStarted: false).isEmpty)  // idle
        #expect(HealthKitIngress.eventGrains["apple_stand_hour"] == "event_start")
        #expect(HealthKitBackfill.introducedKeys.contains("apple_stand_hour"))
        #expect(HealthKitBackfill.introducedKeys.contains("environmental_sound_reduction"))
        #expect(HealthKitIngress.liveGrains["environmental_sound_reduction"] == "sample_start")
    }

    // MARK: State of Mind

    @Test func stateOfMindEncodesValenceAndFiltersByKind() {
        let readings: [StateOfMindReading] = [
            .init(kind: .momentaryEmotion, valence: -0.4, date: t0, source: "Health"),
            .init(kind: .dailyMood, valence: 0.6, date: t0, source: "Health"),
            .init(kind: .momentaryEmotion, valence: 0.2, date: t0.addingTimeInterval(60), source: "Health"),
        ]
        let metrics = StateOfMindDef.metrics(definitions: HealthKitIngress.stateOfMind, readings: readings) { _ in "d" }
        let momentary = metrics.first { $0.name == "mood_valence" }
        let daily = metrics.first { $0.name == "mood_valence_daily" }
        #expect(momentary?.data.count == 2)
        #expect(daily?.data.count == 1)
        #expect(momentary?.units == "valence")
        let only = StateOfMindDef.metrics(definitions: HealthKitIngress.stateOfMind,
                                          readings: [readings[1]]) { _ in "d" }
        #expect(only.map(\.name) == ["mood_valence_daily"])
    }

    // MARK: Grain

    @Test func payloadCarriesGrainForNewKeysOnce() throws {
        let encoder = JSONEncoder()
        encoder.userInfo[healthMetricsContractCodingKey] = true
        for (name, grain) in [("symptom_headache", "event_start"), ("mood_valence", "sample_start"),
                              ("menstrual_cycle_start", "event_start"),
                              ("breathing_disturbances", "sample_start"),
                              ("basal_body_temperature", "sample_start")] {
            let data = try encoder.encode(MetricData(name: name, units: "u", data: []))
            let text = String(decoding: data, as: UTF8.self)
            #expect(text.components(separatedBy: "\"grain\"").count == 2, "grain appears once for \(name)")
            #expect(text.contains("\"grain\":\"\(grain)\""))
        }
    }

    @Test func newQuantityMetricDefsMapUnitsAndAreReadable() throws {
        let defs = HealthKitManager.avgMetrics
        let breathing = try #require(defs.first { $0.name == "breathing_disturbances" })
        #expect(breathing.serverUnits == "count/hr")
        #expect(try #require(defs.first { $0.name == "workout_effort_score" }).serverUnits == "appleEffortScore")
        #expect(defs.contains { $0.name == "estimated_workout_effort_score" })
        #expect(try #require(defs.first { $0.name == "basal_body_temperature" }).serverUnits == "degC")
        #expect(HealthKitManager.allReadTypes.count > 100)
    }

    // MARK: Backfill

    @Test func preexistingKeysExcludeEveryNewKey() {
        let old = HealthKitBackfill.preexistingKeys
        #expect(old.contains("heart_rate"))
        #expect(old.contains("mindful_minutes"))
        #expect(old.contains("step_count"))
        for key in HealthKitBackfill.introducedKeys { #expect(!old.contains(key)) }
        #expect(HealthKitBackfill.introducedKeys.contains("menstrual_cycle_start"))
        #expect(HealthKitBackfill.introducedKeys.contains("breathing_disturbances"))
    }

    @Test func windowsCoverYearInThirtyDayChunks() {
        let end = Date(timeIntervalSince1970: 1_800_000_000)
        let windows = HealthKitBackfill.windows(endingAt: end)
        #expect(windows.count == 13)
        #expect(windows.last?.end == end)
        for pair in zip(windows, windows.dropFirst()) { #expect(pair.0.end == pair.1.start) }
        let span = end.timeIntervalSince(windows[0].start)
        #expect(span > 364 * 86400 && span < 366 * 86400 + 3600)
    }

    @Test func firstSyncSeedsStateAndBackfillsOnlyNewTypes() async throws {
        let state = InMemoryTestSyncState()
        let health = EmptyTestHealthData()
        let engine = try makeTestSyncEngine(state: state, health: health, transport: SuccessTestTransport(),
                                            groups: Set(MetricGroup.allCases))
        _ = await engine.syncNow(reason: .manual)
        let done = try #require(state.value.backfilledTypes)
        #expect(HealthKitBackfill.preexistingKeys.isSubset(of: done))
        #expect(HealthKitBackfill.introducedKeys.isSubset(of: done))
        let fetched = health.newTypeFetches.reduce(into: Set<String>()) { $0.formUnion($1.keys) }
        #expect(!fetched.isEmpty)
        #expect(fetched.isSubset(of: HealthKitBackfill.introducedKeys))
        #expect(health.newTypeFetches.count == 13)
    }

    @Test func typesAreMarkedOnlyAfterTheServerAccepted() async throws {
        let state = InMemoryTestSyncState()
        let health = EmptyTestHealthData(), transport = SuccessTestTransport()
        health.newTypeMetrics = [.init(name: "symptom_headache", units: "ordinal",
                                       data: [.qty(date: "2026-01-01 07:00:00 +0000", value: 1, source: "Health")])]
        transport.metricErrorsByUpload = [2: .http(status: 500, retryAfter: nil)]
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport,
                                            groups: Set(MetricGroup.allCases))
        _ = await engine.syncNow(reason: .manual)
        let afterFailure = try #require(state.value.backfilledTypes)
        #expect(!afterFailure.contains("symptom_headache"))
        #expect(!afterFailure.contains("breathing_disturbances"))
        #expect(HealthKitBackfill.preexistingKeys.isSubset(of: afterFailure))

        // The next user-visible sync retries and marks them after full success.
        transport.metricErrorsByUpload = [:]
        _ = await engine.syncNow(reason: .manual)
        #expect(try #require(state.value.backfilledTypes).contains("symptom_headache"))
    }

    @Test func fetchErrorLeavesTypesPending() async throws {
        let state = InMemoryTestSyncState()
        let health = EmptyTestHealthData()
        health.newTypeError = TestStateError.write
        let engine = try makeTestSyncEngine(state: state, health: health, groups: Set(MetricGroup.allCases))
        _ = await engine.syncNow(reason: .manual)
        #expect(!(try #require(state.value.backfilledTypes)).contains("mood_valence"))
    }

    @Test func completedBackfillIsNotRepeated() async throws {
        let state = InMemoryTestSyncState()
        let health = EmptyTestHealthData()
        let engine = try makeTestSyncEngine(state: state, health: health, groups: Set(MetricGroup.allCases))
        _ = await engine.syncNow(reason: .manual)
        let first = health.newTypeFetches.count
        #expect(first > 0)
        _ = await engine.syncNow(reason: .manual)
        #expect(health.newTypeFetches.count == first)
    }

    @Test func backgroundSyncDoesNotBackfill() async throws {
        let state = InMemoryTestSyncState()
        let health = EmptyTestHealthData()
        let engine = try makeTestSyncEngine(state: state, health: health, groups: Set(MetricGroup.allCases))
        _ = await engine.syncNow(reason: .observer)
        #expect(health.newTypeFetches.isEmpty)
    }

    @Test func disabledGroupKeepsItsTypesPendingUntilEnabled() async throws {
        let state = InMemoryTestSyncState()
        let health = EmptyTestHealthData()
        let engine = try makeTestSyncEngine(state: state, health: health, groups: [.vitals])
        _ = await engine.syncNow(reason: .manual)
        let done = try #require(state.value.backfilledTypes)
        #expect(done.contains("breathing_disturbances"))
        #expect(!done.contains("symptom_headache"))
        let fetched = health.newTypeFetches.reduce(into: Set<String>()) { $0.formUnion($1.keys) }
        #expect(fetched == ["breathing_disturbances", "basal_body_temperature"])
    }
}
