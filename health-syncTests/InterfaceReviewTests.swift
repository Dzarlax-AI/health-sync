import Foundation
import Testing
@testable import health_sync

@MainActor
struct InterfaceReviewTests {
    private func tile(state: String?) -> ScreenTile {
        ScreenTile(id: "spo2", title: "SpO₂", valueText: "97 %", icon: nil, stateText: state, tone: nil, range: nil,
                   rangeText: nil, note: nil, asOf: "2026-12-06", navigation: nil, action: nil)
    }

    @Test func tileDateIsDroppedOnlyWhenTheStateAlreadyNamesIt() throws {
        let date = try #require(ScreenBlockPresentation.asOfText("2026-12-06", screenDate: "2026-12-07"))
        let day = date.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        #expect(ScreenBlockPresentation.tileAsOfText(tile(state: "data from \(day)"), screenDate: "2026-12-07", lang: "en") == nil)
        #expect(ScreenBlockPresentation.tileAsOfText(tile(state: "as usual"), screenDate: "2026-12-07", lang: "en") == date)
        #expect(ScreenBlockPresentation.tileAsOfText(tile(state: nil), screenDate: "2026-12-07", lang: "en") == date)
        #expect(ScreenBlockPresentation.tileAsOfText(tile(state: nil), screenDate: "2026-12-06", lang: "en") == nil)
        #expect(ScreenBlockPresentation.tileAsOfText(tile(state: "данные за 6 дек"), screenDate: "2026-12-07", lang: "ru") == nil)
    }

    @Test func numbersStayWithTheirUnits() {
        #expect(DisplayFormat.keepingUnits("7 ч 5 мин – 8 ч 35 мин") == "7\u{A0}ч\u{A0}5\u{A0}мин – 8\u{A0}ч\u{A0}35\u{A0}мин")
        #expect(DisplayFormat.keepingUnits("14 вдохов/мин") == "14\u{A0}вдохов\u{2060}/\u{2060}мин")
        #expect(DisplayFormat.keepingUnits("Обычно 15,1–18,4 мс") == "Обычно 15,1–18,4\u{A0}мс")
        #expect(DisplayFormat.keepingUnits("as usual") == "as usual")
        #expect(DisplayFormat.breakingBetweenUnits("7 ч 38 мин") == "7\u{A0}ч 38\u{A0}мин")
        #expect(DisplayFormat.sentenceStart("примерно как обычно") == "Примерно как обычно")
    }

    @Test func serverUnitLabelReplacesOnlyAKnownUnit() throws {
        func metric(_ status: String) throws -> MetricSummary {
            let json = #"{"name":"active_energy","units":"kcal","unit_label":"ккал","count":1,"min":"","max":"","unit_status":"\#(status)"}"#
            return try JSONDecoder().decode(MetricSummary.self, from: Data(json.utf8))
        }
        #expect(try metric("known").unitMetadata.displayUnit == "ккал")
        #expect(try metric("mixed").unitMetadata.displayUnit == nil)
        #expect(MetricNameStore(metrics: [try metric("known")]).unitMetadata(for: "active_energy")?.displayUnit == "ккал")
    }

    @Test func inboxKindLineDoesNotRepeatTheTitle() {
        let title = InboxKindHelper.localizedTitle(for: "morning_report")
        #expect(InboxKindHelper.kindLine(for: "morning_report", title: title.uppercased()) == nil)
        #expect(InboxKindHelper.kindLine(for: "morning_report", title: "Other") == title)
    }

    @Test func metricSymbolsPreferTheNarrowerRule() {
        #expect(MetricSymbol.name(for: "sleep_total") == "bed.double")
        #expect(MetricSymbol.name(for: "heart_rate_variability") == "waveform.path.ecg")
        #expect(MetricSymbol.name(for: "resting_heart_rate") == "heart")
        #expect(MetricSymbol.name(for: "something_new") == MetricSymbol.fallback)
    }

    private func comparison(_ id: String, _ status: ScreenComparisonStatus, text: String = "About the same",
                            value: String? = "1", days: Int? = 30, withData: Int? = 30) -> ScreenComparisonRow {
        ScreenComparisonRow(id: id, label: id, valueText: value, baselineText: "2", changeText: nil, status: status,
                            statusText: text, tone: .neutral, trend: nil, days: days, daysWithData: withData,
                            previousDaysWithData: nil, coverageText: "coverage", navigation: nil)
    }

    @Test func steadyTrendsShareOneGroup() {
        let groups = ScreenBlockPresentation.comparisonGroups([
            comparison("a", .stable), comparison("b", .better, text: "Better"), comparison("c", .stable),
            comparison("d", .stable, text: "Unknown status"), comparison("e", .stable, value: nil)
        ])
        #expect(groups.steady.map(\.id) == ["a", "c"])
        #expect(groups.cards.map(\.id) == ["b", "d", "e"])
        let single = ScreenBlockPresentation.comparisonGroups([comparison("b", .better, text: "Better"), comparison("a", .stable)])
        #expect(single.steady.isEmpty && single.cards.map(\.id) == ["b", "a"])
    }

    @Test func unknownStatusesKeepTheirCards() throws {
        let json = """
        {"catalog":10,"enabled":true,"lang":"en","date":"2026-01-01","key":"trends","blocks":[
         {"id":"trends.compare","type":"comparison","comparison":{"period_text":"P","rows":[
          {"id":"a","label":"A","status":"new","status_text":"Same","value_text":"1"},
          {"id":"b","label":"B","status":"new","status_text":"Same","value_text":"2"}]}}]}
        """
        let response = try JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8))
        guard case .comparison(let block) = response.renderableBlocks.first else { Issue.record("no comparison"); return }
        let groups = ScreenBlockPresentation.comparisonGroups(block.rows)
        #expect(groups.steady.isEmpty && groups.cards.map(\.id) == ["a", "b"])
    }

    @Test func failedMetricRequestIsNotAnEmptySeries() {
        #expect(MetricSeries.failure(ServerError.http(500, nil)) != nil)
        #expect(MetricSeries.failure(URLError(.notConnectedToInternet)) != nil)
        #expect(MetricSeries.failure(ServerError.http(404, #"{"error":"unknown screen key"}"#)) == nil)
        #expect(MetricSeries.failure(ServerError.http(404, "404 page not found\n")) != nil)
    }

    @Test func onlyIncompleteCoverageIsShown() {
        #expect(ScreenBlockPresentation.visibleCoverage(comparison("a", .stable)) == nil)
        #expect(ScreenBlockPresentation.visibleCoverage(comparison("a", .stable, withData: 29)) == "coverage")
        #expect(ScreenBlockPresentation.visibleCoverage(comparison("a", .stable, days: nil)) == "coverage")
    }

    @Test func steadyPeriodHasOneHeadline() throws {
        func ids(_ secondStatus: String) throws -> [String] {
            let json = """
            {"catalog":10,"enabled":true,"lang":"en","date":"2026-01-01","key":"trends","blocks":[
             {"id":"trends.headline","type":"callout","callout":{"title":"No changes","body":"Close to before"}},
             {"id":"trends.compare","type":"comparison","title":"Compared","comparison":{"period_text":"P","rows":[
              {"id":"a","label":"A","status":"stable","status_text":"Same","value_text":"1"},
              {"id":"b","label":"B","status":"\(secondStatus)","status_text":"\(secondStatus == "stable" ? "Same" : "Worse")","value_text":"2"}]}}]}
            """
            return ScreenBlockPresentation.renderedIDs(try JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8)))
        }
        #expect(try ids("stable") == ["trends.compare"])
        #expect(try ids("worse") == ["trends.headline", "trends.compare"])
    }

    @Test func inboxOpensOnUnreadOnlyWhenThereAreAny() {
        #expect(InboxFeedPage.Filter.initial(unreadCount: 2) == .unread)
        #expect(InboxFeedPage.Filter.initial(unreadCount: 0) == .all)
    }
}
