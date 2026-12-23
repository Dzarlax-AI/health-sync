import CryptoKit
import Foundation

@MainActor
final class UserDefaultsSyncConfiguration: SyncConfigurationProviding {
    static let shared = UserDefaultsSyncConfiguration()

    private let defaults: UserDefaults
    private let readAPIKey: @MainActor () throws -> String?
    private let records: AccountRecordStore

    init(defaults: UserDefaults = .standard, records: AccountRecordStore? = nil,
         readAPIKey: @escaping @MainActor () throws -> String? = { try KeychainStore.shared.read() }) {
        self.defaults = defaults
        self.records = records ?? .shared
        self.readAPIKey = readAPIKey
    }

    var backgroundSettings: BackgroundSettings {
        BackgroundSettings(enabled: !viewerOnly && bool("backgroundSync", defaultValue: true),
                           interval: TimeInterval(max(1, defaults.object(forKey: "syncIntervalMinutes") as? Int ?? 15) * 60))
    }

    var viewerOnly: Bool { ViewerMode.isOn(in: defaults) }

    func snapshot() throws -> SyncConfiguration {
        let rawURL = defaults.string(forKey: "serverURL") ?? ""
        let key = try readAPIKey()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let endpoint = Self.normalizedEndpoint(rawURL), !key.isEmpty else {
            throw SyncTransportError.configuration
        }

        let viewerOnly = viewerOnly
        var groups = Set<MetricGroup>()
        if !viewerOnly {
            if bool("syncVitals", defaultValue: true) { groups.insert(.vitals) }
            if bool("syncActivity", defaultValue: true) { groups.insert(.activity) }
            if bool("syncSleep", defaultValue: true) { groups.insert(.sleep) }
            if bool("syncOther", defaultValue: true) { groups.insert(.other) }
        }
        let storedMinutes = defaults.object(forKey: "syncIntervalMinutes") as? Int
        let minutes = max(1, storedMinutes ?? 15)
        let fingerprint = Self.fingerprint(endpoint: endpoint, apiKey: key)
        let record = try records.record(for: fingerprint)
        // A device key always has a record from sign-in. Without it the app
        // cannot tell whose state is on this device: wait rather than start
        // anew, which happened once when the record could not be found.
        if record == nil, DeviceKey.matches(key) { throw APIKeyError.failure(errSecItemNotFound) }
        return SyncConfiguration(
            endpoint: endpoint,
            apiKey: key,
            fingerprint: fingerprint,
            metricGroups: groups,
            workoutsEnabled: !viewerOnly && bool("syncWorkouts", defaultValue: true),
            backgroundEnabled: !viewerOnly && bool("backgroundSync", defaultValue: true),
            syncOnLaunch: !viewerOnly && bool("syncOnLaunch", defaultValue: true),
            interval: TimeInterval(minutes * 60),
            workoutHRTimeline: bool("workoutHRTimeline", defaultValue: true),
            viewerOnly: viewerOnly,
            continuedScope: record.flatMap { $0.accountScope == fingerprint ? nil : $0.accountScope },
            deviceID: record?.deviceID
        )
    }

    private func bool(_ key: String, defaultValue: Bool) -> Bool {
        guard defaults.object(forKey: key) != nil else { return defaultValue }
        return defaults.bool(forKey: key)
    }

    static func normalizedEndpoint(_ raw: String) -> URL? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        guard var components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              components.host != nil,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { return nil }
        components.scheme = scheme
        components.host = components.host?.lowercased()
        if components.path == "/" { components.path = "" }
        return components.url
    }

    static func fingerprint(endpoint: URL, apiKey: String) -> String {
        func append(_ value: String, to data: inout Data) {
            let bytes = Data(value.utf8)
            var length = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
            data.append(bytes)
        }
        var input = Data()
        append(endpoint.absoluteString, to: &input)
        append(apiKey, to: &input)
        return SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined()
    }
}

enum SyncRuntime {
    static var isTestMode: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] != nil ||
            env["XCTestBundlePath"] != nil ||
            ProcessInfo.processInfo.arguments.contains("--ui-test-mode") ||
            env["HEALTH_SYNC_TEST_MODE"] == "1" ||
            UserDefaults.standard.bool(forKey: "health-sync.test-mode")
    }

    static var uiFixture: SyncStatus? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--sync-ui-fixture"), args.indices.contains(index + 1) else { return nil }
        switch args[index + 1] {
        case "not-configured": return .notConfigured
        case "no-data": return .noData
        case "accepted": return .accepted
        case "partial": return .partial
        case "retry-pending": return .retryPending
        default: return nil
        }
    }
}
