import Foundation
import Security

/// The server and key the widget reads with.
nonisolated struct WidgetConnection: Codable, Equatable, Sendable {
    let endpoint: URL
    let key: String
}

/// What the app and its widget share: a copy of the connection in the Keychain
/// of the App Group, and the last answer of the server in its folder. The app
/// keeps its own key where it always was, so existing installations need no
/// migration. The App Group name works as a Keychain access group on iOS.
nonisolated struct WidgetStore: Sendable {
    static let group = "group.com.dzarlax.health-sync"
    static let kind = "horizon"
    static let shared = WidgetStore()

    enum Connection: Equatable, Sendable {
        case ready(WidgetConnection)
        case signedOut
        /// Before the first unlock after a restart: keep what is on screen.
        case locked
    }

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrAccount: "health-sync.widget-connection",
         kSecAttrAccessGroup: Self.group]
    }

    func connection() -> Connection {
        var result: AnyObject?
        let status = SecItemCopyMatching(query.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 } as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, let value = try? JSONDecoder().decode(WidgetConnection.self, from: data) else { return .signedOut }
            return .ready(value)
        case errSecInteractionNotAllowed: return .locked
        default: return .signedOut
        }
    }

    /// Returns true when the connection changed. Another account, or none,
    /// removes the stored values of the previous one first.
    @discardableResult
    func setConnection(_ new: WidgetConnection?) -> Bool {
        let old = connection()
        if old == .locked || old == new.map(Connection.ready) ?? .signedOut { return false }
        clearContent()
        guard let new, let data = try? JSONEncoder().encode(new) else {
            SecItemDelete(query as CFDictionary)
            return true
        }
        let attributes: [CFString: Any] = [kSecValueData: data,
                                         kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        }
        return true
    }

    private var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.group)?.appending(path: "widget.json")
    }

    func content() -> WidgetContent? {
        file.flatMap { try? Data(contentsOf: $0) }.flatMap(WidgetContent.init(response:))
    }

    func saveContent(_ data: Data) {
        guard let file else { return }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func clearContent() { if let file { try? FileManager.default.removeItem(at: file) } }

    // MARK: Runs, for the hidden diagnostics screen

    /// How a run of the widget could read Apple Health.
    enum HealthRead: String, Codable, Sendable { case readable, locked, failed, notAsked }

    struct Run: Codable, Equatable, Sendable {
        let at: Date
        let health: HealthRead
    }

    private var defaults: UserDefaults? { UserDefaults(suiteName: Self.group) }

    func runs() -> [Run] {
        defaults?.data(forKey: "runs").flatMap { try? JSONDecoder().decode([Run].self, from: $0) } ?? []
    }

    func record(_ run: Run) {
        let day = run.at.addingTimeInterval(-24 * 60 * 60)
        defaults?.set(try? JSONEncoder().encode(runs().filter { $0.at > day }.suffix(200) + [run]), forKey: "runs")
    }
}
