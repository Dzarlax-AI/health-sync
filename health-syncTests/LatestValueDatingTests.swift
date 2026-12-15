import Foundation
import Testing
@testable import health_sync

/// «If today's value has not arrived, show the latest value with its date»:
/// decoding of the optional server fields (server PR #371) and the helper that
/// decides when a date is worth showing.
@MainActor
struct LatestValueDatingTests {
    private static let en = Locale(identifier: "en_US")

    private func briefing(_ extra: String = "") throws -> BriefingResponse {
        let body = #"{"date":"2026-12-07""# + (extra.isEmpty ? "" : "," + extra) + "}"
        return try JSONDecoder().decode(BriefingResponse.self, from: Data(body.utf8))
    }

    // MARK: Briefing decoding

    @Test func briefingDecodesTodayAndLatestValues() throws {
        let b = try briefing(#""today":"2026-12-07","readiness_latest":{"value":71.4,"date":"2026-12-06"},"energy_latest":{"value":58,"date":"2026-12-05"}"#)
        #expect(b.today == "2026-12-07")
        #expect(b.readinessLatest == DatedValue(value: 71.4, date: "2026-12-06"))
        #expect(b.readinessLatest?.wholeNumber == 71)
        #expect(b.energyLatest == DatedValue(value: 58, date: "2026-12-05"))
    }

    @Test func olderServerWithoutTheFieldsStillDecodes() throws {
        let b = try briefing()
        #expect(b.today == nil)
        #expect(b.readinessLatest == nil)
        #expect(b.energyLatest == nil)
        #expect(b.effectiveToday == "2026-12-07")
    }

    @Test func partialSleepCapsEnergyWithoutChangingTheMeasurement() throws {
        let b = try briefing(#""energy_bank":{"current":84,"capacity":90,"drain_so_far":6,"strain":0,"stress":0,"action_verdict":"push_hard","verdict_reason":"uncapped"},"today_guidance":{"action":"moderate","label":"Moderate","reason":"Partial sleep"}"#)
        #expect(b.displayedEnergyBank?.current == 84)
        #expect(b.displayedEnergyBank?.verdictReason == "Partial sleep")
        #expect(b.displayedEnergyBank?.actionVerdict == "moderate")
        #expect(b.energyBank?.actionVerdict == "push_hard")
        let zero = try briefing(#""energy_bank_current":0,"energy_latest":{"date":"2026-12-06","value":44}"#)
        #expect(zero.standaloneEnergy == DatedValue(value: 0, date: "2026-12-07"))
    }

    @Test func unchangedActionStillUsesFinalExplanation() throws {
        let b = try briefing(#""energy_bank":{"current":84,"capacity":90,"drain_so_far":6,"strain":0,"stress":0,"action_verdict":"moderate","verdict_reason":"uncapped"},"today_guidance":{"action":"moderate","label":"Moderate","reason":"Partial sleep"}"#)
        #expect(b.displayedEnergyBank?.verdictLabel == "Moderate")
        #expect(b.displayedEnergyBank?.verdictReason == "Partial sleep")
        #expect(b.energyBank?.verdictReason == "uncapped")
    }

    @Test func todayFieldWinsOverDate() throws {
        #expect(try briefing(#""today":"2026-12-08""#).effectiveToday == "2026-12-08")
    }

    @Test func malformedFieldsBecomeNilAndNeverFailTheBriefing() throws {
        let cases = [
            #""today":5,"readiness_latest":"x","energy_latest":[1]"#,
            #""today":"yesterday","readiness_latest":{"value":"high","date":"2026-12-06"},"energy_latest":{"value":50}"#,
            #""today":null,"readiness_latest":{"value":50,"date":"6 Dec"},"energy_latest":null"#,
            #""readiness_latest":{},"energy_latest":{"value":null,"date":null}"#,
        ]
        for extra in cases {
            let b = try briefing(extra)
            #expect(b.today == nil)
            #expect(b.readinessLatest == nil)
            #expect(b.energyLatest == nil)
            #expect(b.effectiveToday == "2026-12-07")
        }
    }

    @Test func oneBadFieldKeepsTheGoodOne() throws {
        let b = try briefing(#""readiness_latest":{"value":"x","date":"2026-12-06"},"energy_latest":{"value":40,"date":"2026-12-06T08:00:00Z"}"#)
        #expect(b.readinessLatest == nil)
        #expect(b.energyLatest == DatedValue(value: 40, date: "2026-12-06"))
    }

    @Test func delayedMorningUsesMeasurementDates() throws {
        let b = try briefing(#""energy_bank":{"value_date":"2026-12-05","current":44,"capacity":80,"drain_so_far":0,"strain":0,"stress":0,"action_verdict":"insufficient_data","verdict_reason":""},"readiness_serving":{"status":"stale"},"recovery_pct":90,"readiness_latest":{"date":"2026-12-06","value":0}"#)
        #expect(b.displayedEnergyDate == "2026-12-05")
        #expect(b.displayedEnergyBank?.current == 44)
        #expect(b.displayedRecovery == DatedValue(value: 0, date: "2026-12-06"))
        let updated = try briefing(#""readiness_serving":{"status":"fresh"},"readiness_today":65,"recovery_pct":90,"energy_bank_status":"stale","energy_latest":{"date":"2026-12-05","value":44}"#)
        #expect(updated.displayedRecovery == DatedValue(value: 65, date: "2026-12-07"))
        #expect(updated.displayedEnergyDate == "2026-12-05")
    }

    // MARK: Card and section details

    @Test func metricCardAsOf() throws {
        func card(_ extra: String) throws -> MetricCard {
            let json = #"{"name":"HRV","metric":"hrv","value":"48","unit":"ms""# + extra + "}"
            return try JSONDecoder().decode(MetricCard.self, from: Data(json.utf8))
        }
        #expect(try card(#","as_of":"2026-12-06""#).asOf == "2026-12-06")
        #expect(try card("").asOf == nil)
        #expect(try card(#","as_of":12"#).asOf == nil)
        #expect(try card(#","as_of":"soon""#).asOf == nil)
    }

    @Test func sectionDetailAsOf() throws {
        func detail(_ extra: String) throws -> SectionDetail {
            let json = #"{"label":"Steps","value":"6,200""# + extra + "}"
            return try JSONDecoder().decode(SectionDetail.self, from: Data(json.utf8))
        }
        #expect(try detail(#","as_of":"2026-12-06""#).asOf == "2026-12-06")
        #expect(try detail("").asOf == nil)
        #expect(try detail(#","as_of":{"a":1}"#).asOf == nil)
        #expect(try detail(#","as_of":"nope""#).asOf == nil)
        // The existing four-argument construction keeps working.
        #expect(SectionDetail(label: "a", value: "b", trend: nil, note: nil).asOf == nil)
    }

    @Test func latestMetricRowsSkipMalformedEntries() throws {
        let json = #"[{"metric":"hrv","value":48,"unit":"ms","date":"2026-12-06"},{"metric":"bad","value":"x"}]"#
        let rows = try JSONDecoder().decode([Lenient<LatestValue>].self, from: Data(json.utf8)).compactMap(\.value)
        #expect(rows.map(\.metric) == ["hrv"])
    }

    // MARK: Dated label

    @Test func dateIsShownOnlyWhenNotToday() {
        #expect(LatestDating.shortDate("2026-12-07", today: "2026-12-07", locale: Self.en) == nil)
        #expect(LatestDating.shortDate("2026-12-07T05:00:00Z", today: "2026-12-07", locale: Self.en) == nil)
        #expect(LatestDating.shortDate("2026-12-06", today: "2026-12-07", locale: Self.en) == "Dec 6")
    }

    @Test func unreadableDateIsNeverShown() {
        #expect(LatestDating.shortDate(nil, today: "2026-12-07", locale: Self.en) == nil)
        #expect(LatestDating.shortDate("soon", today: "2026-12-07", locale: Self.en) == nil)
    }

    @Test func unknownTodayDoesNotHideAKnownDate() {
        #expect(LatestDating.shortDate("2026-12-06", today: nil, locale: Self.en) == "Dec 6")
    }

    @Test func labeledAddsTheDateOnlyForOlderValues() {
        #expect(LatestDating.labeled("48 ms", date: "2026-12-06", today: "2026-12-07", locale: Self.en) == "48 ms · Dec 6")
        #expect(LatestDating.labeled("48 ms", date: "2026-12-07", today: "2026-12-07", locale: Self.en) == "48 ms")
        #expect(LatestDating.labeled("48 ms", date: nil, today: "2026-12-07", locale: Self.en) == "48 ms")
    }

    @Test func russianShortDateMatchesTheSleepRing() {
        let ru = Locale(identifier: "ru_RU")
        #expect(LatestDating.shortDate("2026-12-06", today: "2026-12-07", locale: ru) == "6 дек.")
    }

    @Test func domainCardNamesTheDayOnlyForStaleOrPartialOlderData() {
        let label = "Data needs updating"
        func text(_ state: String, _ asOf: String?) -> String {
            TodayDomainPresentation.dataStateText(label, state: state, asOf: asOf, today: "2026-12-07", locale: Self.en)
        }
        #expect(text("stale", "2026-12-04") == "Data needs updating · Dec 4")
        #expect(text("partial", "2026-12-06") == "Data needs updating · Dec 6")
        #expect(text("stale", "2026-12-07") == label)
        #expect(text("stale", nil) == label)
        #expect(text("fresh", "2026-12-04") == label)
        #expect(text("insufficient", "2026-12-04") == label)
    }

    // MARK: Metric page

    @Test func emptyWindowLoadsTheLatestValueAndItsDate() async throws {
        let window = try #require(MetricDateWindow(from: "2026-11-01", to: "2026-11-07"))
        let controller = MetricDetailController(
            data: { metric, _, _ in MetricDataResponse(metric: metric, bucket: "day", agg: "AVG", points: [], bySource: nil, pointsBySource: nil) },
            range: { _ in MetricDateRange(min: "2025-01-01", max: "2026-12-06") },
            latest: { LatestValue(metric: $0, value: 48, unit: "ms", date: "2026-12-06") },
            context: { "account" })
        await controller.load(metric: "hrv", window: window)
        #expect(controller.points.isEmpty)
        #expect(controller.latest?.value == 48)
        #expect(controller.latest?.date == "2026-12-06")
    }

    @Test func emptyWindowFallsBackToTheValueAtTheRangeEnd() async throws {
        let window = try #require(MetricDateWindow(from: "2026-11-01", to: "2026-11-07"))
        let controller = MetricDetailController(
            data: { metric, w, _ in
                let points = w.from == "2026-12-06" ? [DataPoint(date: "2026-12-06", qty: 52, min: nil, max: nil)] : []
                return MetricDataResponse(metric: metric, bucket: "day", agg: "AVG", points: points, bySource: nil, pointsBySource: nil)
            },
            range: { _ in MetricDateRange(min: "2025-01-01", max: "2026-12-06") },
            latest: { _ in throw URLError(.badServerResponse) },
            context: { "account" })
        await controller.load(metric: "hrv", window: window)
        #expect(controller.latest?.value == 52)
        #expect(controller.latest?.date == "2026-12-06")
    }

    @Test func windowWithPointsDoesNotLookUpLatest() async throws {
        let window = try #require(MetricDateWindow(from: "2026-11-01", to: "2026-11-07"))
        let controller = MetricDetailController(
            data: { metric, _, _ in
                MetricDataResponse(metric: metric, bucket: "day", agg: "AVG",
                                   points: [DataPoint(date: "2026-11-07", qty: 1, min: nil, max: nil)], bySource: nil, pointsBySource: nil)
            },
            range: { _ in MetricDateRange(min: "2025-01-01", max: "2026-12-06") },
            latest: { LatestValue(metric: $0, value: 9, unit: "", date: "2026-12-06") },
            context: { "account" })
        await controller.load(metric: "hrv", window: window)
        #expect(controller.latest == nil)
    }
}
