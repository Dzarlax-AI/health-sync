import Foundation
import Testing
@testable import health_sync

struct DeviceSourceProbeTests {
    private func record(_ metric: String = "heart_rate", bundle: String, name: String, product: String?,
                        manufacturer: String? = nil, model: String? = nil) -> DeviceSourceProbe.Record {
        .init(metric: metric, bundle: bundle, name: name, productType: product, manufacturer: manufacturer, model: model)
    }

    private let first = "com.apple.health.11111111-1111-1111-1111-111111111111"
    private let second = "com.apple.health.22222222-2222-2222-2222-222222222222"

    @Test func groupsByDeviceFieldsAndCountsNames() {
        let rows = DeviceSourceProbe.rows([
            record(bundle: first, name: "Name A", product: "Watch0,1", manufacturer: "Apple Inc.", model: "Watch"),
            record(bundle: first, name: "Name B", product: "Watch0,1", manufacturer: "Apple Inc.", model: "Watch"),
            record(bundle: "com.example.ring", name: "Ring", product: nil),
        ])
        #expect(rows.count == 2)
        #expect(rows[0].names == 2 && rows[0].samples == 2)
        #expect(rows[1].productType == DeviceSourceProbe.missing && rows[1].bundle == "com.example.ring")
    }

    @Test func reportHidesNamesAndDeviceIdentifiers() {
        let report = DeviceSourceProbe.report([
            record(bundle: first, name: "Secret Person's Watch", product: "Watch0,1"),
            record(bundle: second, name: "Secret Person's Phone", product: "iPhone0,1"),
        ], days: 14)
        #expect(!report.contains("Secret"))
        #expect(!report.contains("11111111") && !report.contains("22222222"))
        #expect(report.contains("com.apple.health.<id 1>") && report.contains("com.apple.health.<id 2>"))
    }

    @Test func countsNamesThatANewKeyWouldSplit() {
        let replaced = [record(bundle: first, name: "Watch", product: "Watch0,1"),
                        record(bundle: second, name: "Watch", product: "Watch0,2"),
                        record(bundle: "com.example.ring", name: "Ring", product: nil)]
        #expect(DeviceSourceProbe.splitNames(replaced) == 1)
        #expect(DeviceSourceProbe.splitNames([replaced[0], replaced[2]]) == 0)
    }
}
