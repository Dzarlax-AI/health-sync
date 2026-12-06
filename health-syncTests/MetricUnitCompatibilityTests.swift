import HealthKit
import Testing
@testable import health_sync

/// HKQuantity.doubleValue(for:) raises an Objective-C exception (and aborts
/// the app) when the unit does not fit the quantity type, so every query
/// definition must use a unit HealthKit accepts for its type.
struct MetricUnitCompatibilityTests {
    @Test func everyQueryUnitIsCompatibleWithItsQuantityType() {
        let defs = HealthKitManager.avgMetrics + HealthKitManager.sumMetrics
        #expect(!defs.isEmpty)
        for def in defs {
            let type = HKQuantityType(def.identifier)
            #expect(type.is(compatibleWith: def.unit),
                    "\(def.identifier.rawValue) is not compatible with \(def.unit.unitString)")
        }
    }
}
