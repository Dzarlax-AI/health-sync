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

    /// Opens the hidden diagnostics sheet on launch.
    static var opensDiagnostics: Bool { active && arguments.contains("--open-diagnostics-fixture") }

    /// `--settings-open <account|notifications|data|uploadHistory>` pushes a
    /// sub-screen on launch (screenshots and navigation tests).
    static var initialRoute: SettingsRoute? {
        guard active, let index = arguments.firstIndex(of: "--settings-open"),
              arguments.indices.contains(index + 1) else { return nil }
        switch arguments[index + 1] {
        case "account": return .account
        case "notifications": return .notifications
        case "data": return .data
        case "uploadHistory": return .uploadHistory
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
}
