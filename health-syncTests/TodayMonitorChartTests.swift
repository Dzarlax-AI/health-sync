import Foundation
import Testing
@testable import health_sync

struct TodayMonitorChartTests {
    private func tile(_ key: String, low: Double? = 52, high: Double? = 58) throws -> TodayMonitorTile {
        var json: [String: Any] = ["key": key, "label": "L", "value": 56, "state": "usual", "state_label": "usual",
                                   "adverse": false, "explanation_key": key]
        if let low { json["usual_low"] = low }
        if let high { json["usual_high"] = high }
        return try JSONDecoder().decode(TodayMonitorTile.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func toned(_ state: String, adverse: Bool? = nil, favorable: Bool? = nil) throws -> TodayMonitorTile {
        var json: [String: Any] = ["key": "resting_hr", "label": "L", "value": 56, "state": state, "state_label": state]
        if let adverse { json["adverse"] = adverse }
        if let favorable { json["favorable"] = favorable }
        return try JSONDecoder().decode(TodayMonitorTile.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func toneFollowsDirectionOfDeviation() throws {
        #expect(try toned("below", favorable: true).tone == .favorable)
        #expect(try toned("above", adverse: true).tone == .adverse)
        #expect(try toned("above").tone == .neutral)
        #expect(try toned("usual", favorable: true).tone == .neutral)
        #expect(try toned("partial", favorable: true).tone == .neutral)
        // Older servers send no `favorable`: a good-direction deviation stays neutral.
        #expect(try toned("below", adverse: false).favorable == false)
    }

    @Test(arguments: [("resting_hr", "resting_heart_rate"), ("hrv", "heart_rate_variability"),
                      ("respiratory_rate", "respiratory_rate"), ("wrist_temp", "wrist_temperature"),
                      ("spo2", "blood_oxygen_saturation")])
    func tileKeysMapToCatalogMetrics(key: String, metric: String) throws {
        #expect(try tile(key).destination == .metric(metric))
    }

    @Test func sleepOpensSleepTabAndUnknownKeysAreNotNavigable() throws {
        #expect(try tile("sleep_duration").destination == .sleep)
        #expect(try tile("future_thing").destination == nil)
    }

    @Test func bandComesFromTheUsualRange() throws {
        let context = try tile("resting_hr").chartContext(date: "2026-12-07")
        #expect(context.band == 52...58)
        #expect(context.explanationKey == "resting_hr")
        #expect(MonitorChartContext.days == 14)
    }

    @Test func noBandWithoutRangeOrForDeviationTile() throws {
        #expect(try tile("hrv", low: nil, high: nil).chartBand == nil)
        #expect(try tile("hrv", low: 60, high: 50).chartBand == nil)
        #expect(try tile("wrist_temp", low: -0.3, high: 0.3).chartBand == nil)
    }

    @Test func lastPointDateShownOnlyWhenNotToday() {
        #expect(MonitorChartContext.latestDayCaption(lastPoint: "2026-12-07", today: "2026-12-07") == nil)
        #expect(MonitorChartContext.latestDayCaption(lastPoint: nil, today: "2026-12-07") == nil)
        #expect(MonitorChartContext.latestDayCaption(lastPoint: "2026-12-05", today: "2026-12-07")
                == DisplayFormat.day("2026-12-05", style: .short))
    }

    @Test @MainActor func catalogSuppliesMonitorMetricUnit() throws {
        let json = #"{"name":"heart_rate_variability","units":"ms","count":3,"min":"2026-01-01","max":"2026-01-02","unit_status":"known"}"#
        let store = MetricNameStore(metrics: [try JSONDecoder().decode(MetricSummary.self, from: Data(json.utf8))])
        let unit = try #require(store.unitMetadata(for: "heart_rate_variability"))
        #expect(unit.displayUnit == "ms")
        #expect(store.unitMetadata(for: "unknown_id") == nil)
    }

    @Test func monitorSeriesDecodesLeniently() throws {
        let json = #"{"key":"hrv","from":"2026-11-24","to":"2026-12-07","points":[{"date":"2026-12-06","value":52.5},{"date":"2026-12-05","value":null},{"date":"2026-12-04"},{"value":3},{"date":"2026-12-03","value":48}],"extra":1}"#
        let r = try JSONDecoder().decode(MonitorSeriesResponse.self, from: Data(json.utf8))
        #expect(r.points.map(\.date) == ["2026-12-03", "2026-12-06"])
        #expect(r.points.map(\.value) == [48, 52.5])
        let empty = try JSONDecoder().decode(MonitorSeriesResponse.self, from: Data("{}".utf8))
        #expect(empty.points.isEmpty)
    }

    @Test func monitorSeriesFeedsTheMetricChart() throws {
        let window = try #require(MetricDateWindow(from: "2026-11-24", to: "2026-12-07"))
        let r = MonitorSeriesResponse(points: [.init(date: "2026-12-05", value: 40), .init(date: "2026-12-06", value: 60)])
        let chart = r.chartResponse(metric: "heart_rate_variability", window: window)
        #expect(chart.points?.map(\.qty) == [40, 60])
        #expect(chart.summary?.avg == 50 && chart.summary?.last == 60)
        #expect(chart.from == "2026-11-24" && chart.to == "2026-12-07")
    }

    @Test func monitorSeriesFallsBackOnlyWhenTheRouteIsMissing() async throws {
        let window = try #require(MetricDateWindow(from: "2026-11-24", to: "2026-12-07"))
        let fallbackJSON = #"{"metric":"m","bucket":"day","agg":"AVG","points":[{"date":"2026-12-01","qty":7}]}"#
        let fallback = { try JSONDecoder().decode(MetricDataResponse.self, from: Data(fallbackJSON.utf8)) }
        let missing = try await MonitorSeriesLoader.load(
            key: "hrv", metric: "m", window: window,
            series: { _, _, _ in throw ServerError.http(404, "not found") }, fallback: fallback)
        #expect(missing.points?.first?.qty == 7)
        let html = try await MonitorSeriesLoader.load(
            key: "hrv", metric: "m", window: window,
            series: { _, _, _ in throw ServerError.unexpectedContentType("text/html", sample: "") }, fallback: fallback)
        #expect(html.points?.first?.qty == 7)
        await #expect(throws: ServerError.self) {
            _ = try await MonitorSeriesLoader.load(
                key: "hrv", metric: "m", window: window,
                series: { _, _, _ in throw ServerError.http(500, nil) }, fallback: fallback)
        }
        let ok = try await MonitorSeriesLoader.load(
            key: "hrv", metric: "m", window: window,
            series: { k, from, to in
                #expect(k == "hrv" && from == "2026-11-24" && to == "2026-12-07")
                return MonitorSeriesResponse(points: [.init(date: "2026-12-06", value: 55)])
            }, fallback: { throw ServerError.http(500, nil) })
        #expect(ok.points?.first?.qty == 55)
    }
}
