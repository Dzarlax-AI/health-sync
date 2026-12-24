import Foundation

/// Opens the hidden diagnostics screen after `required` taps that all fall
/// within `window` seconds.
struct DiagnosticsTapCounter {
    var required = 5
    var window: TimeInterval = 3
    private(set) var taps: [Date] = []

    /// Records a tap. Returns true when this tap completes the sequence; the
    /// counter then starts over.
    mutating func register(at date: Date) -> Bool {
        taps.removeAll { $0 > date || date.timeIntervalSince($0) > window }
        taps.append(date)
        guard taps.count >= required else { return false }
        taps.removeAll()
        return true
    }
}

struct DiagnosticsSection: Equatable {
    struct Row: Equatable {
        let label: String
        let value: String
    }

    /// English key. The screen localizes it; the copied report keeps English.
    let title: String
    let rows: [Row]
}

/// Everything the diagnostics screen shows. The input deliberately has no
/// field for the API key or the full `SyncConfiguration`, so the report
/// cannot carry a secret.
struct DiagnosticsInput {
    struct App {
        var version: String?
        var build: String?
        var gitRevision: String?
        var systemVersion: String
        var deviceModel: String
    }

    struct Server {
        /// The stored server URL. Only its host is shown.
        var endpoint: URL?
        /// SHA-256 of endpoint and credential. Only its prefix is shown.
        var fingerprint: String?
        /// Why the sync configuration could not be read, if it could not.
        var configurationIssue: String?
        var metricGroups: Set<MetricGroup>?
        var workoutsEnabled: Bool?
    }

    struct Sleep {
        var uploadEnabled: Bool
        var profileID: UUID?
        var peek: SleepCandidateJournal.Peek?
    }

    struct Push {
        var enabled: Bool
        var environment: String
    }

    var generatedAt: Date
    var app: App
    var server: Server
    var syncState: SyncPersistedState?
    var history: [SyncEntry]
    var sleep: Sleep?
    var push: Push?
    /// Runs of the widget in the last 24 hours, and how they could read Apple Health.
    var widgetRuns: [WidgetStore.Run] = []
    var watchRequest: BackgroundSyncDiagnostics.WatchRequest?
    var backgroundEvents: [BackgroundSyncDiagnostics.Event] = []
}

enum DiagnosticsReportBuilder {
    static let historyLimit = 10

    static func sections(_ input: DiagnosticsInput) -> [DiagnosticsSection] {
        var result = [app(input.app), server(input.server), sync(input.syncState)]
        if !input.history.isEmpty { result.append(history(input.history)) }
        result.append(sleep(input.sleep))
        if let push = input.push { result.append(pushSection(push)) }
        if !input.widgetRuns.isEmpty { result.append(widget(input.widgetRuns)) }
        result.append(watch(input.watchRequest))
        return result
    }

    static func plainText(_ input: DiagnosticsInput) -> String {
        var lines = ["Health Sync diagnostics", "generated: " + date(input.generatedAt)]
        // The screen shows the events in a list of its own.
        let events = input.backgroundEvents.isEmpty ? [] : [backgroundEvents(input.backgroundEvents)]
        for section in sections(input) + events {
            lines.append("")
            lines.append("[\(section.title)]")
            lines += section.rows.map { "\($0.label): \($0.value)" }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Formatting

    static let none = "—"

    static func host(_ url: URL?) -> String {
        url?.host(percentEncoded: false) ?? none
    }

    static func shortFingerprint(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return none }
        return String(value.prefix(8))
    }

    static func short(_ value: String?, _ length: Int = 8) -> String {
        guard let value, !value.isEmpty else { return none }
        return String(value.prefix(length))
    }

    static func date(_ value: Date?) -> String {
        guard let value else { return none }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: value)
    }

    static func flag(_ value: Bool?) -> String {
        value.map { $0 ? "yes" : "no" } ?? "unknown"
    }

    static func groups(_ value: Set<MetricGroup>?) -> String {
        guard let value else { return none }
        return value.isEmpty ? "none" : value.map(\.rawValue).sorted().joined(separator: ", ")
    }

    private typealias Row = DiagnosticsSection.Row

    // MARK: - Sections

    private static func widget(_ runs: [WidgetStore.Run]) -> DiagnosticsSection {
        func count(_ read: WidgetStore.HealthRead) -> String { String(runs.count { $0.health == read }) }
        return DiagnosticsSection(title: "Widget", rows: [
            Row(label: "runs in 24 h", value: String(runs.count)),
            Row(label: "last run", value: date(runs.last?.at)),
            Row(label: "runs that sent readings", value: String(runs.count { ($0.sent ?? 0) > 0 })),
            Row(label: "last sent", value: date(runs.last { ($0.sent ?? 0) > 0 }?.at)),
            Row(label: "health readable", value: count(.readable)),
            Row(label: "health locked", value: count(.locked)),
            Row(label: "health not asked", value: count(.notAsked)),
            Row(label: "health failed or empty", value: count(.failed)),
        ])
    }

    private static func watch(_ request: BackgroundSyncDiagnostics.WatchRequest?) -> DiagnosticsSection {
        var rows = [Row(label: "last request for readings", value: date(request?.askedAt))]
        if let request {
            rows.append(Row(label: "result", value: request.result?.rawValue ?? "not finished"))
            rows.append(Row(label: "finished", value: date(request.endedAt)))
        }
        return DiagnosticsSection(title: "Apple Watch", rows: rows)
    }

    private static func backgroundEvents(_ events: [BackgroundSyncDiagnostics.Event]) -> DiagnosticsSection {
        DiagnosticsSection(title: "Background events", rows: BackgroundSyncDiagnostics.grouped(events).map {
            Row(label: date($0.last.date), value: $0.last.kind.rawValue + ($0.count > 1 ? " x\($0.count)" : ""))
        })
    }

    private static func app(_ app: DiagnosticsInput.App) -> DiagnosticsSection {
        var rows = [Row(label: "version", value: app.version ?? none),
                    Row(label: "build", value: app.build ?? none)]
        if let revision = app.gitRevision, !revision.isEmpty {
            rows.append(Row(label: "revision", value: revision))
        }
        rows.append(Row(label: "iOS", value: app.systemVersion))
        rows.append(Row(label: "device", value: app.deviceModel))
        return DiagnosticsSection(title: "App", rows: rows)
    }

    private static func server(_ server: DiagnosticsInput.Server) -> DiagnosticsSection {
        var rows = [Row(label: "host", value: host(server.endpoint)),
                    Row(label: "fingerprint", value: shortFingerprint(server.fingerprint))]
        if let issue = server.configurationIssue {
            rows.append(Row(label: "configuration", value: issue))
        }
        rows.append(Row(label: "metric groups", value: groups(server.metricGroups)))
        rows.append(Row(label: "workouts", value: server.workoutsEnabled.map { flag($0) } ?? none))
        return DiagnosticsSection(title: "Server", rows: rows)
    }

    private static func channel(_ prefix: String, _ channel: ChannelSyncState) -> [Row] {
        [Row(label: "\(prefix).status", value: channel.lastAttemptStatus?.rawValue ?? none),
         Row(label: "\(prefix).scannedThrough", value: date(channel.scannedThrough)),
         Row(label: "\(prefix).acceptedAt", value: date(channel.acceptedAt)),
         Row(label: "\(prefix).acceptedCount", value: String(channel.acceptedCount)),
         Row(label: "\(prefix).pendingSince", value: date(channel.pendingSince)),
         Row(label: "\(prefix).retryAttempt", value: String(channel.retryAttempt)),
         Row(label: "\(prefix).retryAt", value: date(channel.retryAt)),
         Row(label: "\(prefix).failure", value: channel.failure.map { "\($0.code.rawValue): \($0.message)" } ?? none)]
    }

    private static func sync(_ state: SyncPersistedState?) -> DiagnosticsSection {
        guard let state else {
            return DiagnosticsSection(title: "Sync engine", rows: [Row(label: "state", value: "unavailable")])
        }
        var rows = [Row(label: "enabledMetricGroups", value: groups(state.enabledMetricGroups)),
                    Row(label: "generation", value: "\(state.completedGeneration)/\(state.requestedGeneration)")]
        rows += channel("metrics", state.metrics)
        rows.append(Row(label: "followUpMetricsSince", value: date(state.followUpMetricsSince)))
        rows.append(Row(label: "fullResyncStart", value: date(state.fullResyncStart)))
        rows.append(Row(label: "fullResyncEnd", value: date(state.fullResyncEnd)))
        if let progress = state.fullResyncProgress {
            rows.append(Row(label: "fullResync.nextDay", value: date(progress.nextDay)))
            rows.append(Row(label: "fullResync.sleepUploadedThrough", value: date(progress.sleepUploadedThrough)))
        }
        if let oversized = state.oversizedMetrics {
            rows.append(Row(label: "oversized", value: "\(oversized.days.count) days, \(oversized.sleep.count) sleep"))
            rows.append(Row(label: "oversized.attempt", value: String(oversized.attempt)))
            rows.append(Row(label: "oversized.retryAt", value: date(oversized.retryAt)))
        } else {
            rows.append(Row(label: "oversized", value: "0"))
        }
        rows.append(Row(label: "initialSleepHistory", value: state.initialSleepHistoryState?.rawValue ?? none))
        rows += channel("workouts", state.workouts)
        rows.append(Row(label: "followUpWorkoutsSince", value: date(state.followUpWorkoutsSince)))
        return DiagnosticsSection(title: "Sync engine", rows: rows)
    }

    private static func history(_ entries: [SyncEntry]) -> DiagnosticsSection {
        let rows = entries.sorted { $0.date > $1.date }.prefix(historyLimit).map { entry in
            var value = (entry.success ? "ok" : "failed") + ", \(entry.points) points"
            if let error = entry.error, !error.isEmpty { value += ", " + error }
            return Row(label: date(entry.date), value: value)
        }
        return DiagnosticsSection(title: "Sync history", rows: rows)
    }

    private static func hold(_ hold: SleepCandidateLedger.Hold?) -> String {
        switch hold {
        case nil: return none
        case .awaitingMode: return "awaiting server mode"
        case .recheckAcknowledgement: return "recheck acknowledgement"
        case .rejected(let status): return "rejected HTTP \(status)"
        }
    }

    private static func sleep(_ sleep: DiagnosticsInput.Sleep?) -> DiagnosticsSection {
        guard let sleep else {
            return DiagnosticsSection(title: "Sleep candidates",
                                      rows: [Row(label: "writer", value: "no sync configuration")])
        }
        var rows = [Row(label: "upload enabled", value: flag(sleep.uploadEnabled)),
                    Row(label: "profile", value: short(sleep.profileID?.uuidString.lowercased()))]
        guard let peek = sleep.peek else { return DiagnosticsSection(title: "Sleep candidates", rows: rows) }
        rows.append(Row(label: "partition", value: short(peek.partition, 12)))
        rows.append(Row(label: "journal file", value: peek.fileExists ? (peek.decodeFailed ? "unreadable" : "present") : "missing"))
        rows.append(Row(label: "enrollment marker", value: peek.markerConfirmed.map { $0 ? "confirmed" : "missing or different" } ?? "unknown"))
        guard let ledger = peek.ledger else { return DiagnosticsSection(title: "Sleep candidates", rows: rows) }
        rows.append(Row(label: "historyFloor", value: date(ledger.historyFloor)))
        rows.append(Row(label: "initialReadComplete", value: flag(ledger.initialReadComplete)))
        rows.append(Row(label: "initialReadAttemptedAt", value: date(ledger.initialReadAttemptedAt)))
        rows.append(Row(label: "nights", value: String(ledger.nights.count)))
        let newestWake = ledger.nights.compactMap { night in
            night.input.candidate.stages.filter { $0.kind.isAsleep }.map(\.end).max()
        }.max()
        rows.append(Row(label: "newest wake", value: date(newestWake)))
        rows.append(Row(label: "source names", value: String(Set(ledger.nights.map(\.sourceName)).count)))
        rows.append(Row(label: "first-party sources", value: String(ledger.firstPartySourceIDs?.count ?? 0)))
        rows.append(Row(label: "pending", value: String(ledger.pending.count)))
        if let oldest = ledger.pending.first {
            rows.append(Row(label: "oldest.attempts", value: String(oldest.attempts)))
            rows.append(Row(label: "oldest.retryAt", value: date(oldest.retryAt)))
            rows.append(Row(label: "oldest.hold", value: hold(oldest.hold)))
            rows.append(Row(label: "oldest.early", value: flag(oldest.early ?? false)))
        }
        if let acceptance = ledger.lastAcceptance {
            rows.append(Row(label: "lastAcceptance.packet", value: short(acceptance.packetID)))
            rows.append(Row(label: "lastAcceptance.serverID", value: String(acceptance.serverID)))
            rows.append(Row(label: "lastAcceptance.at", value: date(acceptance.acceptedAt)))
        } else {
            rows.append(Row(label: "lastAcceptance", value: none))
        }
        let review = ledger.review
        rows.append(Row(label: "review.at", value: date(review.reviewedAt)))
        rows.append(Row(label: "review.unknownZone", value: String(review.unknownZone)))
        rows.append(Row(label: "review.incomplete", value: String(review.incomplete)))
        rows.append(Row(label: "review.ambiguousSource", value: String(review.ambiguousSource)))
        for (index, source) in (review.rejectedSources ?? []).enumerated() {
            rows.append(Row(label: "review.rejected[\(index)]", value: source))
        }
        rows.append(Row(label: "review.oversized", value: String(review.oversized)))
        rows.append(Row(label: "review.retainedNights", value: String(review.retainedNights.count)))
        return DiagnosticsSection(title: "Sleep candidates", rows: rows)
    }

    private static func pushSection(_ push: DiagnosticsInput.Push) -> DiagnosticsSection {
        DiagnosticsSection(title: "Push", rows: [Row(label: "enabled", value: flag(push.enabled)),
                                                 Row(label: "APNs environment", value: push.environment)])
    }
}
