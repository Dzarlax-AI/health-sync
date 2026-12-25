import CryptoKit
import Foundation
import Security

/// The server and key the widget reads with.
nonisolated struct WidgetConnection: Codable, Equatable, Sendable {
    let endpoint: URL
    let key: String

    /// Tells one account from another without the key itself.
    var fingerprint: String {
        SHA256.hash(data: Data("\(endpoint.absoluteString)\n\(key)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// What the app and its widget share: a copy of the connection in the Keychain
/// of the App Group, and the last answer of the server in its folder. The app
/// keeps its own key where it always was, so existing installations need no
/// migration. The App Group name works as a Keychain access group on iOS and watchOS;
/// the watch and the iPhone each have a Keychain and a folder of their own.
nonisolated struct WidgetStore: Sendable {
    static let group = "group.com.dzarlax.health-sync"
    static let kind = "horizon"
    static let shared = WidgetStore()

    /// Tests keep their accounts and questions apart from those of the app.
    var space = ""

    enum Connection: Equatable, Sendable {
        case ready(WidgetConnection)
        case signedOut
        /// Before the first unlock after a restart, or the Keychain failed: keep what is on screen.
        case locked
    }

    var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrAccount: "health-sync.widget-connection" + space,
         kSecAttrAccessGroup: Self.group]
    }

    func connection() -> Connection {
        var result: AnyObject?
        let status = SecItemCopyMatching(query.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 } as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, let value = try? JSONDecoder().decode(WidgetConnection.self, from: data) else { return .signedOut }
            return .ready(value)
        case errSecItemNotFound: return .signedOut
        // Any other failure says nothing about the account.
        default: return .locked
        }
    }
}
