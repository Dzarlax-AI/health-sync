import Foundation
import Testing
@testable import health_sync

@MainActor
struct MetricSourceTests {
    private let deviceID = "com.apple.health.11111111-2222-3333-4444-555555555555"

    private func json(_ payload: HealthPayload) throws -> [String: Any] {
        let body = try JSONEncoder().encode(payload)
        let root = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        return try #require(root["data"] as? [String: Any])
    }

    @Test func appleBundleLosesItsDeviceIdentifier() throws {
        let watch = try #require(MetricSource(source: "My Watch", bundle: deviceID, productType: "Watch0,0"))
        #expect(watch.bundle == "com.apple.health")
        #expect(watch.productType == "Watch0,0")
        let ring = try #require(MetricSource(source: "Ring", bundle: "com.example.ring", productType: nil))
        #expect(ring.bundle == "com.example.ring" && ring.productType == nil)
    }

    @Test func badFieldsAreDroppedAndAnEmptySourceIsSkipped() throws {
        let long = String(repeating: "a", count: 129)
        #expect(try #require(MetricSource(source: "S", bundle: "com.example", productType: long)).productType == nil)
        #expect(try #require(MetricSource(source: "S", bundle: "com.example", productType: "a\u{0}b")).productType == nil)
        #expect(MetricSource(source: "S", bundle: " ", productType: nil) == nil)
        #expect(MetricSource(source: "", bundle: "com.example", productType: nil) == nil)
    }

    @Test func uploadListsEachSourceOnceAndLeavesPointsAlone() throws {
        let watch = try #require(MetricSource(source: "Watch", bundle: deviceID, productType: "Watch0,0"))
        let phone = try #require(MetricSource(source: "Phone", bundle: deviceID, productType: "iPhone0,0"))
        let data = try json(HealthPayload(metrics: [
            MetricData(name: "step_count", units: "count",
                       data: [.qty(date: "d1", value: 1, source: "Watch"), .qty(date: "d2", value: 2, source: "Phone")],
                       sources: [watch, phone]),
            // The phone has no point here, but the list already holds it.
            MetricData(name: "heart_rate", units: "bpm", data: [.avg(date: "d1", value: 60, source: "Watch")],
                       sources: [watch]),
        ]))
        let sources = try #require(data["metric_sources"] as? [[String: String]])
        #expect(sources == [
            ["source": "Phone", "source_bundle": "com.apple.health", "source_product_type": "iPhone0,0"],
            ["source": "Watch", "source_bundle": "com.apple.health", "source_product_type": "Watch0,0"],
        ])
        let metrics = try #require(data["metrics"] as? [[String: Any]])
        #expect(Set(metrics[0].keys) == ["name", "units", "data"])
        let point = try #require((metrics[0]["data"] as? [[String: Any]])?.first)
        #expect(Set(point.keys) == ["date", "qty", "source"])
    }

    @Test func sourcesWithoutPointsAreNotSent() throws {
        let phone = try #require(MetricSource(source: "Phone", bundle: deviceID, productType: "iPhone0,0"))
        let data = try json(HealthPayload(metrics: [
            MetricData(name: "step_count", units: "count", data: [.qty(date: "d", value: 1, source: "Watch")],
                       sources: [phone]),
        ]))
        #expect(data["metric_sources"] == nil)
    }
}
