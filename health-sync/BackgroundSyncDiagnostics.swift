import Foundation
import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
final class BackgroundSyncDiagnostics {
    static let shared = BackgroundSyncDiagnostics()

    enum Kind: String, Codable {
        case observer, backgroundTask, dailyResync, unlock, serverWake, watchWake
        case accepted, noData, partial, deferred, locked, credentialsUnavailable
        case cancelled, expired, disabled, scheduled, schedulerFailed
        case deliveryEnabled, deliveryFailed, observerFailed, registrationFailed, keyMigrationFailed

        var label: String {
            switch self {
            case .observer: return String(localized: "HealthKit background update")
            case .backgroundTask: return String(localized: "Background sync started")
            case .dailyResync: return String(localized: "Daily resync started")
            case .unlock: return String(localized: "Protected data became available")
            case .serverWake: return String(localized: "Woken by the server")
            case .watchWake: return String(localized: "Asked by the watch")
            case .accepted: return String(localized: "Background upload accepted")
            case .noData: return String(localized: "No new background data")
            case .partial: return String(localized: "Background upload partially accepted")
            case .deferred: return String(localized: "Background sync deferred")
            case .locked: return String(localized: "Waiting for device unlock")
            case .credentialsUnavailable: return String(localized: "API key temporarily unavailable")
            case .cancelled: return String(localized: "Background sync cancelled")
            case .expired: return String(localized: "Background execution time expired")
            case .disabled: return String(localized: "Background delivery disabled")
            case .scheduled: return String(localized: "Background task scheduled")
            case .schedulerFailed: return String(localized: "Background scheduling failed")
            case .deliveryEnabled: return String(localized: "HealthKit delivery enabled")
            case .deliveryFailed: return String(localized: "HealthKit delivery setup failed")
            case .observerFailed: return String(localized: "HealthKit observer failed")
            case .registrationFailed: return String(localized: "Background task registration failed")
            case .keyMigrationFailed: return String(localized: "API key access update deferred")
            }
        }
    }

    struct Event: Codable, Identifiable {
        let id: UUID
        let date: Date
        let kind: Kind
    }

    /// Equal events close in time, shown as one row.
    struct EventGroup: Identifiable {
        /// The newest event of the group.
        var last: Event
        var count: Int
        var id: UUID { last.id }
    }

    /// The last time the watch asked for new readings. Kept apart from the events:
    /// a few HealthKit updates push everything else out of them.
    struct WatchRequest: Codable, Equatable {
        let askedAt: Date
        /// Nil until the sync ends, also when iOS stopped the app before that.
        var endedAt: Date?
        var result: Kind?
    }

    private(set) var events: [Event]
    private(set) var watchRequest: WatchRequest?
    private(set) var lastAccepted: Date?
    private let defaults: UserDefaults
    private let clock: () -> Date
    private let eventsKey = "health-sync.background-events.v1"
    private let receiptKey = "health-sync.background-receipt.v1"
    private let watchKey = "health-sync.watch-request.v1"

    init(defaults: UserDefaults = .standard, clock: @escaping () -> Date = Date.init) {
        self.defaults = defaults; self.clock = clock
        events = (defaults.data(forKey: eventsKey).flatMap { try? JSONDecoder().decode([Event].self, from: $0) } ?? []).suffix(40).map { $0 }
        lastAccepted = defaults.object(forKey: receiptKey) as? Date
        watchRequest = defaults.data(forKey: watchKey).flatMap { try? JSONDecoder().decode(WatchRequest.self, from: $0) }
        if SyncRuntime.isTestMode && ProcessInfo.processInfo.arguments.contains("--background-diagnostics-fixture") {
            let date = Date(timeIntervalSince1970: 1_790_000_000)
            lastAccepted = date
            events = [Event(id: UUID(), date: date, kind: .accepted),
                      Event(id: UUID(), date: date, kind: .accepted),
                      Event(id: UUID(), date: date, kind: .accepted),
                      Event(id: UUID(), date: date.addingTimeInterval(60), kind: .locked)]
        }
    }

    // Closed event vocabulary: no credentials, URLs, payloads, or error text.
    func record(_ kind: Kind) {
        let date = clock()
        events.append(Event(id: UUID(), date: date, kind: kind))
        events = Array(events.suffix(40))
        if kind == .accepted || kind == .partial {
            lastAccepted = date
            defaults.set(date, forKey: receiptKey)
        }
        if let data = try? JSONEncoder().encode(events) { defaults.set(data, forKey: eventsKey) }
    }

    func recordOutcome(_ outcome: SyncOutcome) { record(Self.kind(of: outcome)) }

    /// Returns the request, to pass to `watchRequestEnded`.
    func watchAsked() -> WatchRequest {
        let request = WatchRequest(askedAt: clock())
        saveWatchRequest(request)
        return request
    }

    /// Ignored when a newer request has come since.
    func watchRequestEnded(_ asked: WatchRequest, _ outcome: SyncOutcome) {
        guard var request = watchRequest, request.askedAt == asked.askedAt else { return }
        request.endedAt = clock()
        request.result = Self.kind(of: outcome)
        saveWatchRequest(request)
    }

    private func saveWatchRequest(_ request: WatchRequest) {
        watchRequest = request
        if let data = try? JSONEncoder().encode(request) { defaults.set(data, forKey: watchKey) }
    }

    private static func kind(of outcome: SyncOutcome) -> Kind {
        switch outcome {
        case .accepted: .accepted
        case .acceptedNoData: .noData
        case .partial: .partial
        case .locked: .locked
        case .deferred(let failure): failure.code == .locked ? .locked : .deferred
        case .cancelled: .cancelled
        case .disabled: .disabled
        case .alreadyRunning: .deferred
        }
    }

    /// Newest first. HealthKit reports every type on its own, so one sync leaves
    /// many equal events in a row.
    static func grouped(_ events: [Event], within gap: TimeInterval = 60) -> [EventGroup] {
        var groups: [EventGroup] = []
        for event in events.reversed() {
            if let group = groups.last, group.last.kind == event.kind,
               abs(group.last.date.timeIntervalSince(event.date)) <= gap {
                groups[groups.count - 1].count += 1
            } else {
                groups.append(EventGroup(last: event, count: 1))
            }
        }
        return groups
    }
}

struct BackgroundDiagnosticsView: View {
    private let diagnostics = BackgroundSyncDiagnostics.shared
    @State private var refreshStatus = UIApplication.shared.backgroundRefreshStatus
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            SectionHeader(title: "Background diagnostics")
                .accessibilityIdentifier("background-diagnostics-title")
            Text("Background timing is controlled by iOS. HealthKit updates can trigger additional syncs.")
                .foregroundStyle(Color.dsTextSecondary)
            Text(refreshStatus == .available ? String(localized: "System background refresh is available") : String(localized: "System background refresh is restricted or disabled"))
            Text(lowPower ? String(localized: "Low Power Mode is on") : String(localized: "Low Power Mode is off"))
            if let date = diagnostics.lastAccepted {
                Text("Last background receipt on this device")
                Text(date, format: .dateTime.day().month().hour().minute())
            }
            if diagnostics.events.isEmpty {
                Text("No background events recorded yet")
            }
            ForEach(BackgroundSyncDiagnostics.grouped(diagnostics.events).prefix(12)) { group in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: group.count > 1 ? "\(group.last.kind.label) ×\(group.count)" : group.last.kind.label)
                    Text(group.last.date, format: .dateTime.day().month().hour().minute().second())
                        .foregroundStyle(Color.dsTextTertiary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("background-event-" + group.last.kind.rawValue)
            }
        }
        .font(.dsCaption)
        .foregroundStyle(Color.dsText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing)
        .dsCard()
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in refreshSystemState() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.backgroundRefreshStatusDidChangeNotification)) { _ in refreshSystemState() }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in refreshSystemState() }
    }

    private func refreshSystemState() {
        refreshStatus = UIApplication.shared.backgroundRefreshStatus
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    }
}
