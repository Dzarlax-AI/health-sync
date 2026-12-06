import Foundation

/// Reader-facing metric names from the server catalog (`GET /api/metrics`).
/// The app ships no metric names of its own except as a fallback while the
/// catalog has not loaded or lacks an id.
@Observable
final class MetricNameStore {
    static let shared = MetricNameStore()

    struct Entry: Equatable {
        let displayName: String?
        let shortName: String?
    }

    private(set) var entries: [String: Entry] = [:]
    private var loading = false

    init(metrics: [MetricSummary] = []) { update(metrics) }

    func update(_ metrics: [MetricSummary]) {
        guard !metrics.isEmpty else { return }
        var next: [String: Entry] = [:]
        for metric in metrics {
            next[metric.name] = Entry(displayName: metric.displayName?.nonBlank,
                                      shortName: metric.shortName?.nonBlank)
        }
        entries = next
    }

    /// Catalog name for a machine id, or nil when the catalog has none.
    func name(for id: String, preferShort: Bool = false) -> String? {
        guard let entry = entries[id] else { return nil }
        return preferShort ? (entry.shortName ?? entry.displayName) : (entry.displayName ?? entry.shortName)
    }

    func name(for id: String, preferShort: Bool = false, fallback: String) -> String {
        name(for: id, preferShort: preferShort) ?? fallback
    }

    /// Loads the catalog once when a screen needs names but none are known.
    func ensureLoaded() async {
        guard entries.isEmpty, !loading else { return }
        loading = true
        defer { loading = false }
        if let metrics = try? await ServerClient.shared.listMetrics() { update(metrics) }
    }
}

private extension String {
    var nonBlank: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}

/// Catalog ids of the sleep stage series.
enum SleepStageMetric {
    static func id(for stage: String) -> String? {
        switch stage {
        case "Deep": "sleep_deep"
        case "Core": "sleep_core"
        case "REM": "sleep_rem"
        case SleepNight.unspecifiedStage: "sleep_unspecified"
        case "Awake": "sleep_awake"
        default: nil
        }
    }
}
