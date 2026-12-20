import Foundation

/// The server address and key the app uses. They are saved only as a pair:
/// a key must never be used with an address it was not entered for.
@MainActor
struct SavedConnection {
    var defaults: UserDefaults = .standard
    var readKey: () throws -> String? = { try KeychainStore.shared.read() }
    var writeKey: (String) throws -> Void = { try KeychainStore.shared.write($0) }

    private static let urlKey = "serverURL"

    var url: String { defaults.string(forKey: Self.urlKey) ?? "" }
    var endpoint: URL? { UserDefaultsSyncConfiguration.normalizedEndpoint(url) }

    /// The trimmed key, nil when none is saved.
    func key() throws -> String? {
        let key = try readKey()?.trimmingCharacters(in: .whitespacesAndNewlines)
        return key?.isEmpty == false ? key : nil
    }

    /// Saves both or neither. When the server changes, the old key is removed
    /// first, so an interruption leaves the app signed out, never with the old
    /// key pointed at the new server.
    func replace(url newURL: String, key newKey: String) throws {
        let oldURL = url, oldKey = try readKey() ?? ""
        if UserDefaultsSyncConfiguration.normalizedEndpoint(newURL) == endpoint {
            try writeKey(newKey)
            defaults.set(newURL, forKey: Self.urlKey)
            return
        }
        if !oldKey.isEmpty { try writeKey("") }
        defaults.set(newURL, forKey: Self.urlKey)
        do { try writeKey(newKey) } catch {
            defaults.set(oldURL, forKey: Self.urlKey)
            try? writeKey(oldKey)
            throw error
        }
    }
}
