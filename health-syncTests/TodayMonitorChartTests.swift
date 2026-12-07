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
}
