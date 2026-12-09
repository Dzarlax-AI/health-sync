import Foundation

/// UI-test-only switches for the Settings screens. Every one is gated by the
/// explicit `--ui-test-mode` launch argument and never affects production.
enum SettingsFixtures {
    private static var arguments: [String] { ProcessInfo.processInfo.arguments }
    private static var active: Bool { arguments.contains("--ui-test-mode") }

    /// Pretends a server and API key are saved and an account answered.
    static var connected: Bool { active && arguments.contains("--settings-connected-fixture") }

    /// Answers the system notification permission prompt as "allowed" without
    /// showing it (the real answer depends on the simulator's saved state).
    static var grantsNotificationPermission: Bool {
        active && arguments.contains("--notification-permission-granted-fixture")
    }

    /// `--export-progress-fixture` shows a running history export in Diagnostics.
    @MainActor
    static var exportProgress: HistoryExportProgress? {
        guard active, arguments.contains("--export-progress-fixture") else { return nil }
        var march2019 = DateComponents(year: 2019, month: 3, day: 10)
        march2019.timeZone = TimeZone(identifier: "Europe/Belgrade")
        return HistoryExportProgress(phase: .reading(.metrics, Calendar(identifier: .gregorian).date(from: march2019)!),
                                     done: 37, planned: 390, written: 30, bytes: 12_345_678,
                                     timeZoneID: "Europe/Belgrade")
    }

    /// Opens the hidden diagnostics sheet on launch.
    static var opensDiagnostics: Bool { active && arguments.contains("--open-diagnostics-fixture") }

    /// `--settings-open <account|notifications|data|uploadHistory|reports>` pushes a
    /// sub-screen on launch (screenshots and navigation tests).
    static var initialRoute: SettingsRoute? {
        guard active, let index = arguments.firstIndex(of: "--settings-open"),
              arguments.indices.contains(index + 1) else { return nil }
        switch arguments[index + 1] {
        case "account": return .account
        case "notifications": return .notifications
        case "data": return .data
        case "uploadHistory": return .uploadHistory
        case "reports": return .reports
        default: return nil
        }
    }

    static var account: UserSettings? {
        guard connected else { return nil }
        let json = #"{"username":"alexey","tenant":"alexey","is_admin":true,"timezone":"Europe/Belgrade","report_lang":"en"}"#
        return try? JSONDecoder().decode(UserSettings.self, from: Data(json.utf8))
    }

    /// `--push-server-status-fixture <name>` forces the push transport state
    /// shown on the Notifications screen.
    static var pushServerStatus: PushServerStatus? {
        guard active, let index = arguments.firstIndex(of: "--push-server-status-fixture"),
              arguments.indices.contains(index + 1) else { return nil }
        switch arguments[index + 1] {
        case "not-configured": return .notConfiguredOnServer
        case "untrusted-relay": return .untrustedRelayURL
        case "app-attest-unsupported": return .appAttestUnsupported
        default: return nil
        }
    }

    /// `--report-settings-fixture` answers the Reports & language screen from
    /// memory (the real client refuses network calls in UI-test mode).
    @MainActor
    static var reportSettingsService: ReportSettingsService? {
        guard active, arguments.contains("--report-settings-fixture") else { return nil }
        let store = ReportSettingsFixtureStore()
        return ReportSettingsService(
            loadSettings: { store.settings },
            saveSettings: { update, _ in
                if let value = update.reportLang { store.settings.reportLang = value }
                if let value = update.timezone { store.settings.timezone = value }
                if let value = update.preferredSleepSource { store.settings.preferredSleepSource = value }
            },
            loadGoal: { store.goal },
            saveGoal: { request, _ in
                store.goal = SleepGoalResponse(goal: .init(effectiveDate: request.effectiveDate,
                                                           goalHours: request.goalHours,
                                                           version: "manual-goal-v1"))
                return store.goal
            },
            account: { "fixture-account" }
        )
    }
}

@MainActor
private final class ReportSettingsFixtureStore {
    var settings = ReportSettingsResponse(
        reportLang: "en", timezone: "Europe/Belgrade", preferredSleepSource: "",
        sleepSources: ["Alexey's Apple Watch", "RingConn"])
    var goal = SleepGoalResponse(goal: .init(effectiveDate: "2026-12-01", goalHours: 7.5, version: "manual-goal-v1"))
}
