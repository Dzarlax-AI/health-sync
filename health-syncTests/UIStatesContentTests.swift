import Foundation
import SwiftUI
import Testing
@testable import health_sync

/// States, content and server-value rules from the UI audit (ST-1, E1, S2/S3,
/// S7, CO-8, BL-2, BL-4, D6).
@MainActor
struct UIStatesContentTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    // MARK: Errors that need Settings

    @Test func onlyConfigurationFailuresSendTheUserToSettings() {
        let settings: [DashboardError.Kind] = [.missingConfig, .invalidURL, .unauthorized]
        let retry: [DashboardError.Kind] = [.offline, .serverUnavailable, .unreachable,
                                            .unexpectedResponse, .configurationChanged, .other]
        for kind in settings {
            #expect(DashboardError(kind: kind, message: "", detail: nil).needsSettings)
        }
        for kind in retry {
            #expect(!DashboardError(kind: kind, message: "", detail: nil).needsSettings)
        }
        #expect(DashboardError.make(ServerError.missingConfig)?.kind == .missingConfig)
        #expect(DashboardError.make(ServerError.http(401, nil))?.needsSettings == true)
        #expect(DashboardError.make(ServerError.http(503, nil))?.needsSettings == false)
    }

    // MARK: Chart colours (CO-8)

    @Test func semanticTokenWinsOverHex() {
        #expect(DashboardChartColor.token(semantic: "sleep", hex: "#e11d48") == .sleep)
        #expect(DashboardChartColor.token(semantic: "HEART", hex: nil) == .heart)
    }

    @Test func serverHexValuesMapToDesignTokens() {
        #expect(DashboardChartColor.token(semantic: nil, hex: "#e11d48") == .heart)
        #expect(DashboardChartColor.token(semantic: nil, hex: "#FB7185") == .heart)
        #expect(DashboardChartColor.token(semantic: nil, hex: "#059669") == .activity)
        #expect(DashboardChartColor.token(semantic: nil, hex: "#0ea5e9") == .cardio)
        #expect(DashboardChartColor.token(semantic: nil, hex: "#d97706") == .warn)
        #expect(DashboardChartColor.token(semantic: nil, hex: "#8b5cf6") == .sleep)
    }

    @Test func unknownColoursFallBackToTheCaller() {
        #expect(DashboardChartColor.token(semantic: "neon", hex: "#123456") == nil)
        #expect(DashboardChartColor.resolve(token: nil, hex: nil) == nil)
        #expect(DashboardChartColor.resolve(token: nil, hex: "not-a-colour") == nil)
    }

    @Test func sectionChartDecodesOptionalColorToken() throws {
        let chart = try decode(SectionChart.self, ##"{"label":"HRV","color":"#e11d48","color_token":"heart"}"##)
        #expect(chart.colorToken == "heart")
        let legacy = try decode(SectionChart.self, ##"{"label":"HRV","color":"#e11d48"}"##)
        #expect(legacy.colorToken == nil)
    }

    // MARK: Sleep (S2, S3, S7)

    @Test func structureShowsOnlyStagesTheServerSent() throws {
        let unstaged = try decode(SleepNight.self, """
        {"date":"2026-12-05","asleep_hours":6.5,"unspecified_hours":6.5,"awake_hours":0.4,
         "source":"RingConn","stages_measured":false}
        """)
        #expect(unstaged.structureStages.map(\.key) == [SleepNight.unspecifiedStage, "Awake"])
        #expect(unstaged.stagesNotMeasured)

        let staged = try decode(SleepNight.self, """
        {"date":"2026-12-05","deep_hours":1,"rem_hours":1.5,"core_hours":4,"awake_hours":0.3,
         "source":"Apple Watch","stages_measured":true}
        """)
        #expect(staged.structureStages.map(\.key) == ["Deep", "REM", "Core", "Awake"])
        #expect(!staged.stagesNotMeasured)
    }

    @Test func unspecifiedBandIsNotCalledAsleep() {
        #expect(SleepNight.unspecifiedStage != "Asleep")
        #expect(SleepStageLegend.label(for: SleepNight.unspecifiedStage) == "Unspecified sleep")
        let night = SleepNight(date: "2026-12-05", unspecifiedHours: 0.5)
        #expect(night.stageSegments.map(\.stage) == [SleepNight.unspecifiedStage])
    }

    @Test func latestNightIsTheNewestDateWhateverTheOrder() {
        let nights = ["2026-12-03", "2026-12-05", "2026-12-04"].map { SleepNight(date: $0) }
        #expect(SleepNight.latest(in: nights)?.date == "2026-12-05")
        #expect(SleepNight.latest(in: []) == nil)
    }

    @Test func olderServersThatIgnoreDayCountsAreDetected() {
        #expect(ServerWindow.honors(days: 7, from: "2026-11-30", to: "2026-12-06"))
        // A server before #350 answers its default 30-night window.
        #expect(!ServerWindow.honors(days: 7, from: "2026-11-07", to: "2026-12-06"))
        #expect(!ServerWindow.honors(days: 7, from: nil, to: nil))
        #expect(ServerWindow.honorsLatest(from: "2026-08-01", to: "2026-08-01", nights: 1))
        #expect(ServerWindow.honorsLatest(from: nil, to: nil, nights: 0))
        #expect(!ServerWindow.honorsLatest(from: "2026-11-07", to: "2026-12-06", nights: 0))
        #expect(!ServerWindow.honorsLatest(from: "2026-11-07", to: "2026-12-06", nights: 12))
    }

    @Test func lastNightPrefersTheServersNewestNightAndSurvivesItsFailure() {
        let old = SleepNight(date: "2026-08-01")
        let range = ["2026-12-03", "2026-12-05"].map { SleepNight(date: $0) }
        // A night older than the selected range still shows (`latest=1`).
        #expect(SleepNight.lastNight(latest: .loaded(old), series: [], previous: nil)?.date == "2026-08-01")
        #expect(SleepNight.lastNight(latest: .loaded(SleepNight(date: "2026-12-05")), series: range,
                                     previous: nil)?.date == "2026-12-05")
        // A night that arrived between the two requests is not hidden.
        #expect(SleepNight.lastNight(latest: .loaded(SleepNight(date: "2026-12-04")), series: range,
                                     previous: nil)?.date == "2026-12-05")
        #expect(SleepNight.lastNight(latest: .loaded(nil), series: [], previous: old) == nil)
        // The latest request failed: the range, then the previous night.
        #expect(SleepNight.lastNight(latest: .failed, series: range, previous: old)?.date == "2026-12-05")
        #expect(SleepNight.lastNight(latest: .failed, series: [], previous: old)?.date == "2026-08-01")
    }

    // MARK: Date windows (BL-4)

    @Test func windowEndingTodayUsesTheGivenZone() throws {
        let instant = try #require(ISO8601DateFormatter().date(from: "2026-03-29T03:00:00Z"))
        let utc = MetricDateWindow.endingToday(days: 7, now: instant, timeZone: .gmt)
        #expect(utc.from == "2026-03-23" && utc.to == "2026-03-29")
        let west = MetricDateWindow.endingToday(days: 7, now: instant, timeZone: TimeZone(secondsFromGMT: -8 * 3600)!)
        #expect(west.to == "2026-03-28")
        let single = MetricDateWindow.endingToday(days: 0, now: instant, timeZone: .gmt)
        #expect(single.from == single.to)
    }

    // MARK: Legacy AI text (BL-2)

    @Test func legacyAIUsesStructuredFieldsWithoutParsingHeadings() throws {
        let structured = try decode(AIBriefingResponse.self, """
        {"date":"2026-12-05","lang":"en","insight":"SLEEP\\nold","sleep":" Slept well ","recommendation":"Walk",
         "blocks":{},"generating":false,"disabled":false}
        """)
        let sections = TodayAISections(response: structured)
        #expect(sections.sleep == "Slept well")
        #expect(sections.recommendation == "Walk")
        #expect(sections.fallback.isEmpty)

        let legacy = try decode(AIBriefingResponse.self, """
        {"date":"2026-12-05","lang":"en","insight":"SLEEP\\nShort night.\\nRECOMMENDATION\\nRest.",
         "blocks":{},"generating":false,"disabled":false}
        """)
        let fallback = TodayAISections(response: legacy)
        #expect(fallback.sleep.isEmpty && fallback.recommendation.isEmpty)
        #expect(fallback.fallback == "SLEEP\nShort night.\nRECOMMENDATION\nRest.")
    }

    // MARK: Energy window (D6)

    @Test func energyHistoryRequestsTheWindowItShows() async {
        #expect(EnergyDataController.historyDays == 14)
    }

    // MARK: Fixtures

    @Test func inboxFixtureDecodesAndFiltersUnread() throws {
        #expect(try InboxFixtures.feed(filter: nil).items.count == 3)
        let unread = try InboxFixtures.feed(filter: "unread")
        #expect(unread.items.map(\.id) == [InboxFixtures.reportID])
        #expect(try InboxFixtures.detail(id: InboxFixtures.reportID).body?.isEmpty == false)
        #expect(InboxFixtures.pending().prompts.count == 1)
        #expect(try InboxFixtures.readAll().unreadCount == 0)
    }

    @Test func explanationFixtureDecodesBlocks() throws {
        let response = try ExplanationScreenFixtures.explanation(key: ExplanationScreenFixtures.sleepKey, date: nil)
        #expect(response.title == "Fixture sleep duration")
        #expect(response.blocks.map(\.kind) == [.summary, .equation, .contributions, .changes, .facts, .notes])
        #expect(response.blocks.filter(\.isTechnical).count == 1)
        #expect(ExplanationScreenFixtures.comparison().explanationKey == ExplanationScreenFixtures.sleepKey)
    }
}
