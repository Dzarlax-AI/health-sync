import Foundation
import Testing
@testable import health_sync

/// The app renders server-computed values (health_dashboard #338) and never
/// falls back to deriving them when an older server omits them.
@MainActor
struct ServerDerivedValuesTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    // MARK: - /api/sleep/nights

    @Test func sleepNightsDecodeServerStagesAndEfficiency() throws {
        let response = try decode(SleepNightsResponse.self, #"""
        {"from":"2026-11-01","to":"2026-11-02","nights":[
          {"date":"2026-11-01","asleep_hours":7,"awake_hours":0.5,"deep_hours":1.2,"rem_hours":1.6,
           "core_hours":4.2,"efficiency":93.3,"efficiency_eligible":true,"efficiency_reason":"eligible"},
          {"date":"2026-11-02","asleep_hours":6.5,"unspecified_hours":6.5,
           "efficiency_eligible":false,"efficiency_reason":"missing_awake","stages_measured":false,"source":"RingConn","future":1}
        ]}
        """#)
        #expect(response.from == "2026-11-01")
        #expect(response.nights.count == 2)
        let staged = response.nights[0]
        #expect(staged.asleepHours == 7)
        #expect(staged.deepHours == 1.2)
        #expect(staged.unspecifiedHours == nil)
        #expect(staged.efficiency == 93.3)
        #expect(staged.efficiencyEligible == true)
        let coarse = response.nights[1]
        #expect(coarse.efficiency == nil)
        #expect(coarse.efficiencyEligible == false)
        #expect(coarse.efficiencyReason == "missing_awake")
        #expect(coarse.awakeHours == nil)
        #expect(coarse.stagesNotMeasured)
        #expect(coarse.displayedSource == "RingConn")
        #expect(!staged.stagesNotMeasured)
        #expect(staged.displayedSource == nil)
    }

    @Test func sleepNightsTolerateNullListAndMalformedOptionalFields() throws {
        #expect(try decode(SleepNightsResponse.self, #"{"nights":null}"#).nights.isEmpty)
        #expect(try decode(SleepNightsResponse.self, #"{}"#).nights.isEmpty)
        let night = try decode(SleepNight.self, #"{"date":"2026-11-01","efficiency":"high","deep_hours":null}"#)
        #expect(night.efficiency == nil)
        #expect(night.deepHours == nil)
        #expect(throws: (any Error).self) { try decode(SleepNight.self, #"{"asleep_hours":7}"#) }
    }

    @Test func sleepEfficiencyIsTheServerValueOrAPlaceholder() {
        #expect(SleepPresentation.efficiencyText(93.3) == "93%")
        #expect(SleepPresentation.efficiencyFraction(50) == 0.5)
        #expect(SleepPresentation.efficiencyFraction(120) == 1)
        #expect(SleepPresentation.efficiencyText(nil) == "—")
        #expect(SleepPresentation.efficiencyFraction(nil) == nil)
        // A night with hours but no server efficiency is not recomputed.
        let night = SleepNight(date: "2026-11-01", asleepHours: 7, awakeHours: 1)
        #expect(SleepPresentation.efficiencyText(night.efficiency) == "—")
    }

    @Test func sleepHoursFormatServerValuesAndMissingOnes() {
        #expect(SleepPresentation.hours(7.5) == String(localized: "\(7)h \(30)m"))
        #expect(SleepPresentation.hours(0.25) == String(localized: "\(15)m"))
        #expect(SleepPresentation.hours(nil) == "—")
    }

    @Test func stageSegmentsKeepStackOrderAndSkipMissingStages() {
        let night = SleepNight(date: "2026-11-01", asleepHours: 7, awakeHours: 0.5,
                               deepHours: 1, remHours: 2, coreHours: 4)
        #expect(night.stageSegments.map(\.stage) == ["Deep", "Core", "REM", "Awake"])
        #expect(night.stageSegments.map(\.hours) == [1, 4, 2, 0.5])
        #expect(!night.hasUnspecified)
        #expect(!night.stagesNotMeasured)
        #expect(SleepNight(date: "2026-11-01").stageSegments.isEmpty)
    }

    // MARK: - /api/metrics/data summary

    @Test func metricDataDecodesOptionalServerSummary() throws {
        let with = try decode(MetricDataResponse.self, #"""
        {"metric":"step_count","bucket":"day","agg":"SUM","points":[{"date":"2026-11-01","qty":10}],
         "summary":{"last":10,"avg":8.5,"min":7,"max":10,"points":2,"aggregation":"SUM",
                    "rule":"unweighted_mean_of_bucket_values"}}
        """#)
        #expect(with.summary == MetricDataSummary(last: 10, avg: 8.5, min: 7, max: 10, points: 2,
                                                  aggregation: "SUM", rule: "unweighted_mean_of_bucket_values"))
        let without = try decode(MetricDataResponse.self, #"{"metric":"step_count","bucket":"day","agg":"SUM","points":[{"date":"2026-11-01","qty":10}]}"#)
        #expect(without.summary == nil)
        #expect(without.points?.count == 1)
        let malformed = try decode(MetricDataResponse.self, #"{"metric":"m","bucket":"day","agg":"AVG","summary":"bad"}"#)
        #expect(malformed.summary == nil)
        let partial = try decode(MetricDataResponse.self, #"{"metric":"m","bucket":"day","agg":"AVG","summary":{"avg":3}}"#)
        #expect(partial.summary?.avg == 3)
        #expect(partial.summary?.last == nil)
    }

    @Test func metricStatsShowServerSummaryOrPlaceholders() {
        let stats = MetricStatsPresentation(
            summary: MetricDataSummary(last: 12_000, avg: 8_500.4, min: 42.26, max: 12_000),
            unit: "steps")
        // Grouping and the decimal separator follow the app locale.
        #expect(stats.last == "\(DisplayFormat.number(12_000)) steps")
        #expect(stats.avg == "\(DisplayFormat.number(8_500)) steps")
        #expect(stats.min == "\(DisplayFormat.number(42.3)) steps")
        #expect(stats.max == stats.last)
        let missing = MetricStatsPresentation(summary: nil, unit: "kg")
        #expect(missing == MetricStatsPresentation(summary: MetricDataSummary(), unit: ""))
        #expect([missing.last, missing.avg, missing.min, missing.max].allSatisfy { $0 == "—" })
        let partial = MetricStatsPresentation(summary: MetricDataSummary(avg: 3.5), unit: "")
        #expect(partial.avg == DisplayFormat.number(3.5))
        #expect(partial.last == "—")
    }

    // MARK: - /api/readiness-history change

    @Test func readinessHistoryDecodesOptionalServerChange() throws {
        let with = try decode(ReadinessHistoryResponse.self, #"""
        {"points":[{"date":"2026-11-01","score":60},{"date":"2026-11-09","score":71}],
         "change":{"from_date":"2026-11-01","to_date":"2026-11-09","from_score":60,"to_score":71,"delta":11}}
        """#)
        #expect(with.points.count == 2)
        #expect(with.change == ReadinessChange(fromDate: "2026-11-01", toDate: "2026-11-09",
                                               fromScore: 60, toScore: 71, delta: 11))
        let without = try decode(ReadinessHistoryResponse.self, #"{"points":[{"date":"2026-11-01","score":60},{"date":"2026-11-09","score":71}]}"#)
        #expect(without.change == nil)
        #expect(ReadinessPresentation.comparison(change: without.change, pointCount: without.points.count) == nil)
        let malformed = try decode(ReadinessHistoryResponse.self, #"{"points":[],"change":{"from_date":"x"}}"#)
        #expect(malformed.change == nil)
    }

    // MARK: - Server verdicts for stages and source

    @Test func missingStageFieldsAssertNothing() throws {
        // Zero or absent stage hours without `stages_measured` must not read as "not measured".
        let night = try decode(SleepNight.self, #"{"date":"2026-11-01","asleep_hours":6,"unspecified_hours":6,"deep_hours":0}"#)
        #expect(night.stagesMeasured == nil)
        #expect(!night.stagesNotMeasured)
        #expect(night.displayedSource == nil)
        #expect(SleepPresentation.hours(night.remHours) == "—")
    }

    @Test func stagesNotMeasuredOnlyWhenServerSaysFalse() throws {
        #expect(try decode(SleepNight.self, #"{"date":"d","stages_measured":false}"#).stagesNotMeasured)
        #expect(!(try decode(SleepNight.self, #"{"date":"d","stages_measured":true}"#).stagesNotMeasured))
        // Malformed values decode leniently to "unknown".
        let bad = try decode(SleepNight.self, #"{"date":"d","stages_measured":"no","source":5}"#)
        #expect(bad.stagesMeasured == nil && bad.source == nil)
        // Null stage hours stay nil, not zero.
        let nullStages = try decode(SleepNight.self, #"{"date":"d","deep_hours":null,"rem_hours":null,"core_hours":null,"stages_measured":false}"#)
        #expect(nullStages.deepHours == nil && nullStages.stageSegments.isEmpty)
    }

    @Test func sourceIsServerSelectedAndHiddenWhenBlank() throws {
        #expect(try decode(SleepNight.self, #"{"date":"d","source":"Apple Watch"}"#).displayedSource == "Apple Watch")
        #expect(try decode(SleepNight.self, #"{"date":"d","source":null}"#).displayedSource == nil)
        #expect(try decode(SleepNight.self, #"{"date":"d","source":"  "}"#).displayedSource == nil)
    }

    // MARK: - Explanation date

    @Test func explanationQueryCarriesTheBriefingDate() {
        let withDate = ServerClient.explanationQuery(lang: "en", date: "2026-11-01")
        #expect(withDate.contains(URLQueryItem(name: "date", value: "2026-11-01")))
        #expect(!ServerClient.explanationQuery(lang: "en", date: nil).contains { $0.name == "date" })
        #expect(ExplanationWhyButton(key: "readiness", date: "2026-11-01").date == "2026-11-01")
    }
}
