import Foundation
import Testing
@testable import health_sync

@MainActor struct MetricSeriesTests {
    @Test func isolatedVersionNegotiation() {
        #expect(ServerClient.screenCatalog(for: "metric") == 7)
        #expect(ServerClient.screenCatalog(for: "today") == 5)
        #expect(ServerClient.screenCatalog(for: "section") == 5)
        let params = ["metric": "step_count", "days": "30"]
        #expect(ServerClient.screenQuery(params: params, lang: "ru", catalog: 6).contains(URLQueryItem(name: "catalog", value: "6")))
        #expect(ServerClient.screenQuery(params: params, lang: "ru").contains(URLQueryItem(name: "catalog", value: "5")))
    }

    @Test func extendedSeriesOnlyInMetricCatalogSeven() throws {
        func accepts(_ fields: String, version: Int = 7, date: String = "2026-12-15") throws -> Bool {
            let json = """
            {"key":"metric","title":"Item","enabled":true,"catalog":\(version),"date":"\(date)",
             "params":{"metric":"new_metric","days":"7"},
             "range":{"param":"days","selected":7,"options":[7,30,90]},
             "blocks":[{"id":"s","type":"metric_series","metric_series":{"unit":"u","coverage":"7 days",
                 "from":"2026-12-09","to":"2026-12-15",\(fields)}}]}
            """
            let response = try JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8))
            return response.matchesMetric("new_metric", days: 7)
        }

        let signed = #""kind":"line","signed":true,"band":{"low":-3,"high":1,"label":"Typical"},"points":[{"date":"2026-12-15","value":-1,"text":"−1 u"}]"#
        let records = #""kind":"records","points":[{"date":"2026-12-15","value":1,"text":"Recorded"}]"#
        let empty = #""kind":"points","points":[],"last_available":"2026-11-15""#
        #expect(try accepts(signed))
        #expect(try accepts(records))
        #expect(try accepts(empty, date: "2026-11-15"))
        #expect(try !accepts(signed, version: 6))
        #expect(try !accepts(records, version: 6))
        #expect(try !accepts(empty, version: 6, date: "2026-11-15"))
        #expect(try !accepts(empty))
        #expect(try !accepts(empty.replacingOccurrences(of: "2026-11-15", with: "2026-12-15")))
        #expect(try !accepts(signed.replacingOccurrences(of: "true", with: "false")))
        #expect(try !accepts(records + #","trend":"trend""#))
        #expect(try !accepts(records + #","signed":true"#))
    }

    @Test func singleAndConstantValuesHaveAnAscendingDomain() throws {
        let json = """
        {"kind":"points","unit":"u","coverage":"1/7","from":"2026-12-09","to":"2026-12-15",
         "points":[{"date":"2026-12-15","value":0.25,"text":"0.25"}]}
        """
        let series = try JSONDecoder().decode(MetricSeries.self, from: Data(json.utf8))
        #expect(series.explicitDomain(metric: "mood_valence") == -1.0...1.0)
        let domain = try #require(series.explicitDomain(metric: "other"))
        #expect(domain.lowerBound < 0.25 && domain.upperBound > 0.25)
    }

    @Test func automaticRefreshPreservesOnlyDaysStillOnTheChart() throws {
        let first = try MetricCatalogFixtures.changingScreen(days: 7)
        let updated = try MetricCatalogFixtures.changingScreen(days: 30)
        #expect(first.matchesMetric("active_energy", days: 7))
        #expect(first.retainedMetricDay("2026-12-04") == "2026-12-04")
        #expect(updated.retainedMetricDay("2026-12-04") == nil)
        #expect(updated.retainedMetricDay("2026-12-10") == "2026-12-10")
    }

    @Test func quietReadsGetTheFullRequestTimeout() {
        #expect(MetricSeries.waitLimit(quiet: false) == .seconds(3))
        #expect(MetricSeries.waitLimit(quiet: true) == .seconds(ServerClient.requestTimeout))
        #expect(MetricSeries.waitLimit(quiet: true) > ServerScreenContainerModel.nativeWaitLimit)
    }

    @Test func sparseDataAndInvalidResponses() throws {
        let json = """
        {"key":"metric","title":"Steps","enabled":true,"catalog":6,"date":"2026-12-15",
        "params":{"metric":"step_count","days":"7"},
        "range":{"param":"days","selected":7,"options":[7,30,90]},
        "blocks":[{"id":"future","type":"new"},{"type":"metric_series","id":"series",
        "metric_series":{"unit":"steps","kind":"bar","coverage":"2/7","from":"2026-12-09","to":"2026-12-15",
        "points":[{"date":"2026-12-10","value":0,"text":"0 steps"},{"date":"2026-12-15","value":4,"text":"4 steps"}]}}]}
        """
        func decode(_ value: String) throws -> ScreenResponse {
            try JSONDecoder().decode(ScreenResponse.self, from: Data(value.utf8))
        }
        let response = try decode(json)
        #expect(response.matchesMetric("step_count", days: 7))
        #expect(!response.matchesMetric("step_count", days: 30))
        #expect(!response.matchesMetric("night_heart_rate", days: 7))
        #expect(response.renderableBlocks.count == 1)
        let withBand = json.replacingOccurrences(of: #""kind":"bar""#, with:
            #""kind":"bar","band":{"low":2,"high":5,"label":"Typical 2–5"},"trend":"Up this week""#)
        let enriched = try decode(withBand)
        #expect(enriched.matchesMetric("step_count", days: 7))
        guard case .metricSeries(_, let series) = enriched.renderableBlocks.first else {
            Issue.record("Expected the series")
            return
        }
        #expect(series.band?.low == 2)
        #expect(series.band?.high == 5)
        #expect(series.band?.label == "Typical 2–5")
        #expect(series.trend == "Up this week")
        for bad in [withBand.replacingOccurrences(of: #""low":2"#, with: #""low":6"#),
                    withBand.replacingOccurrences(of: "Typical 2–5", with: " "),
                    json.replacingOccurrences(of: "value\":0", with: "value\":-1"),
                    json.replacingOccurrences(of: "2026-12-10", with: "2026-12-15"),
                    json.replacingOccurrences(of: "2026-12-10", with: "2026-12-01"),
                    json.replacingOccurrences(of: "true", with: "false"),
                    json.replacingOccurrences(of: "catalog\":6", with: "catalog\":5")] {
            let decoded = try decode(bad)
            #expect(!decoded.matchesMetric("step_count", days: 7))
        }
    }
}
