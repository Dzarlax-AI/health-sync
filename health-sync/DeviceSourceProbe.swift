#if DEBUG
@preconcurrency import HealthKit
import SwiftUI
import UIKit

// MARK: - Device source probe (debug builds only)
//
// Records which device fields HealthKit really returns for a watch, an iPhone
// and a ring, before the app starts to send them. It reads the last days,
// uploads nothing and never shows a display name: a name carries a person's
// name, so the report only counts the distinct names behind each key.

nonisolated enum DeviceSourceProbe {
    struct Record: Sendable, Equatable {
        let metric, bundle, name: String
        let productType, manufacturer, model: String?
    }

    struct Row: Equatable {
        let metric, bundle, productType, manufacturer, model: String
        /// Distinct display names behind these fields. More than one means the
        /// fields cannot replace the name as a key.
        let names: Int
        let samples: Int
    }

    static let missing = "—"

    /// Apple's first-party bundles end in a per-device UUID. Number them so
    /// the report keeps "same or different" without the identifier.
    static func maskedBundles(_ bundles: Set<String>) -> [String: String] {
        var result: [String: String] = [:]
        var next = 1
        for bundle in bundles.sorted() {
            if SleepCandidateCapture.isFirstPartyBundle(bundle) {
                result[bundle] = "com.apple.health.<id \(next)>"
                next += 1
            } else {
                result[bundle] = bundle
            }
        }
        return result
    }

    static func rows(_ records: [Record]) -> [Row] {
        struct Key: Hashable { let metric, bundle, productType, manufacturer, model: String }
        let masked = maskedBundles(Set(records.map(\.bundle)))
        var names: [Key: Set<String>] = [:]
        var counts: [Key: Int] = [:]
        for r in records {
            let key = Key(metric: r.metric, bundle: masked[r.bundle] ?? r.bundle, productType: r.productType ?? missing,
                          manufacturer: r.manufacturer ?? missing, model: r.model ?? missing)
            names[key, default: []].insert(r.name)
            counts[key, default: 0] += 1
        }
        return counts.map { key, count in
            Row(metric: key.metric, bundle: key.bundle, productType: key.productType, manufacturer: key.manufacturer,
                model: key.model, names: names[key]?.count ?? 0, samples: count)
        }
        .sorted { ($0.metric, $0.bundle, $0.productType, $0.model, $0.manufacturer)
            < ($1.metric, $1.bundle, $1.productType, $1.model, $1.manufacturer) }
    }

    /// Display names written under more than one (bundle, product type): one
    /// history today, several after a switch to the new key.
    static func splitNames(_ records: [Record]) -> Int {
        Dictionary(grouping: records, by: \.name).values
            .filter { Set($0.map { $0.bundle + "|" + ($0.productType ?? "") }).count > 1 }.count
    }

    static func report(_ records: [Record], days: Int) -> String {
        var lines = ["Health Sync device sources, last \(days) days",
                     "display names that would split: \(splitNames(records))",
                     "metric | bundle | productType | manufacturer | model | names | samples"]
        lines += rows(records).map {
            [$0.metric, $0.bundle, $0.productType, $0.manufacturer, $0.model, String($0.names), String($0.samples)]
                .joined(separator: " | ")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

extension HealthKitManager {
    /// Reads only what the report needs; nothing is stored or uploaded.
    func deviceSourceProbe(days: Int, now: Date = Date()) async throws -> [DeviceSourceProbe.Record] {
        guard await !ViewerMode.isOn else { throw CancellationError() }
        let types: [(String, HKSampleType)] = [
            ("heart_rate", HKQuantityType(.heartRate)),
            ("heart_rate_variability", HKQuantityType(.heartRateVariabilitySDNN)),
            ("resting_heart_rate", HKQuantityType(.restingHeartRate)),
            ("blood_oxygen_saturation", HKQuantityType(.oxygenSaturation)),
            ("step_count", HKQuantityType(.stepCount)),
            ("active_energy", HKQuantityType(.activeEnergyBurned)),
            ("sleep", HKCategoryType(.sleepAnalysis)),
            ("workout", HKObjectType.workoutType()),
        ]
        // A clean install has no Health access yet; granted types do not ask again.
        try await store.requestAuthorization(toShare: [], read: Set(types.map { $0.1 }))
        let start = Calendar.current.date(byAdding: .day, value: -days, to: now) ?? now
        let predicate = HKQuery.predicateForSamples(withStart: start, end: now)
        var out: [DeviceSourceProbe.Record] = []
        for (metric, type) in types {
            // View only may be turned on while the report is running.
            guard await !ViewerMode.isOn else { throw CancellationError() }
            let records: [DeviceSourceProbe.Record] = try await runQuery { completion in
                HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit,
                              sortDescriptors: nil) { _, raw, error in
                    if let error { completion(.failure(error)); return }
                    completion(.success((raw ?? []).map {
                        .init(metric: metric, bundle: $0.sourceRevision.source.bundleIdentifier,
                              name: $0.sourceRevision.source.name, productType: $0.sourceRevision.productType,
                              manufacturer: $0.device?.manufacturer, model: $0.device?.model)
                    }))
                }
            }
            out += records
        }
        // It may also have been turned on during the last query.
        guard await !ViewerMode.isOn else { throw CancellationError() }
        return out
    }
}

struct DeviceSourceProbeView: View {
    private static let days = 14
    @State private var report: String?
    @State private var running = false

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            Button {
                running = true
                Task {
                    do {
                        report = DeviceSourceProbe.report(try await HealthKitManager.shared.deviceSourceProbe(days: Self.days),
                                                          days: Self.days)
                    } catch {
                        report = String(describing: error)
                    }
                    running = false
                }
            } label: {
                Text(verbatim: running ? "Reading device sources…" : "Device sources (debug)")
            }
            .disabled(running)
            .accessibilityIdentifier("device-source-probe")
            if let report {
                Button { UIPasteboard.general.string = report } label: { Text(verbatim: "Copy device sources") }
                Text(verbatim: report)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .textSelection(.enabled)
            }
        }
        .buttonStyle(.bordered)
        .tint(Color.dsHorizonAccent)
        .font(.dsCaption)
    }
}
#endif
