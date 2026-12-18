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
        var plain: String? = nil
        /// Catalog unit and its status, for screens opened without a catalog row.
        var units: String = ""
        var unitStatus: String? = nil
        var unitLabel: String? = nil
    }

    private(set) var entries: [String: Entry] = [:]
    /// Server URL + account + content language the entries belong to.
    private(set) var context: String?
    private var loading = false

    init(metrics: [MetricSummary] = []) { update(metrics) }

    /// Replaces the catalog, including with an empty one, so names the new
    /// catalog no longer has fall back locally.
    func update(_ metrics: [MetricSummary], context: String? = nil) {
        self.context = context
        var next: [String: Entry] = [:]
        for metric in metrics {
            next[metric.name] = Entry(displayName: metric.displayName?.nonBlank,
                                      shortName: metric.shortName?.nonBlank,
                                      plain: metric.plain?.nonBlank,
                                      units: metric.units, unitStatus: metric.unitStatus,
                                      unitLabel: metric.unitLabel)
        }
        entries = next
    }

    /// Catalog name for a machine id, or nil when the catalog has none.
    func name(for id: String, preferShort: Bool = false) -> String? {
        guard let entry = entries[id] else { return nil }
        return preferShort ? (entry.shortName ?? entry.displayName) : (entry.displayName ?? entry.shortName)
    }

    /// Catalog unit metadata for a machine id, or nil when the catalog has none.
    func unitMetadata(for id: String) -> MetricUnitMetadata? {
        entries[id].map { MetricUnitMetadata(metric: id, units: $0.units, status: $0.unitStatus, label: $0.unitLabel) }
    }

    func name(for id: String, preferShort: Bool = false, fallback: String) -> String {
        name(for: id, preferShort: preferShort) ?? fallback
    }

    /// Loads the catalog when none is known for the active server, account
    /// and content language; reuses it while that context is unchanged.
    func ensureLoaded() async {
        guard !loading else { return }
        let key = await ServerClient.shared.metricCatalogContext()
        if context == key { return }
        // Names from another server or language must not be shown.
        if context != nil || !entries.isEmpty { update([], context: nil) }
        loading = true
        defer { loading = false }
        guard let metrics = try? await ServerClient.shared.listMetrics() else { return }
        // Configuration changed while the request was in flight.
        guard await ServerClient.shared.metricCatalogContext() == key else { return }
        update(metrics, context: key)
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
