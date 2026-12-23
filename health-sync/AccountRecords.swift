import Foundation

/// What this device knows about one saved key: whose sync state it continues
/// and how the server names this device. Never holds the key itself.
struct AccountRecord: Codable, Equatable {
    /// `UserDefaultsSyncConfiguration.fingerprint` of the endpoint and key.
    let fingerprint: String
    /// Owner of the sync state. The first key of a profile owns its state under
    /// its own fingerprint; later keys of the same profile keep that value.
    var accountScope: String
    let endpoint: String
    var username: String?
    /// The profile's storage on the server: the same name can be given to
    /// another profile later.
    var tenant: String?
    /// The server's id of this device. Only device keys have one, and push
    /// registration with such a key must use it.
    var deviceID: String?
    /// `full` or `read` for a device key, nil for the profile's shared key.
    var access: String?
}

/// Kept in the Keychain next to the key: both survive a reinstall, so the
/// sleep journal of a reinstalled app still finds its own partition.
@MainActor
final class AccountRecordStore {
    static let shared = AccountRecordStore(store: KeychainStore.accountRecords)
    /// Old keys are forgotten beyond this bound, least recently used first.
    private static let limit = 20

    private let store: APIKeyStore
    private var cached: [AccountRecord]?

    init(store: APIKeyStore) { self.store = store }

    /// Oldest first; the last one belongs to the key used most recently.
    /// Throws while the Keychain is locked: answering "no record" then would
    /// make a known profile look like a new account and reset its state.
    func all() throws -> [AccountRecord] {
        if let cached { return cached }
        // An empty answer is not remembered: if it was wrong, the next read
        // must see the records instead of treating every key as new.
        guard let text = try store.read() else { return [] }
        let records = try JSONDecoder().decode([AccountRecord].self, from: Data(text.utf8))
        cached = records
        return records
    }

    func record(for fingerprint: String) throws -> AccountRecord? {
        try all().last { $0.fingerprint == fingerprint }
    }

    /// Adds or replaces the record of a key and makes it the most recent one.
    func save(_ record: AccountRecord) throws {
        cached = nil // Never rewrite the list from a stale read.
        var records = try all()
        guard records.last != record else { return }
        records.removeAll { $0.fingerprint == record.fingerprint }
        records.append(record)
        records = Array(records.suffix(Self.limit))
        try store.write(String(decoding: JSONEncoder().encode(records), as: UTF8.self))
        cached = records
    }

    /// Remembers which profile the server named for a key, so a later sign-in
    /// can tell the same person from another one even if this key is revoked.
    /// A device key gets its record at sign-in; `create` is false for one, so a
    /// missing record is never replaced by one that starts its state anew.
    func noteProfile(_ username: String?, tenant: String?, endpoint: URL, fingerprint: String,
                     create: Bool = true) throws {
        guard let username, !username.isEmpty else { return }
        guard var record = try record(for: fingerprint)
            ?? (create ? AccountRecord(fingerprint: fingerprint, accountScope: fingerprint,
                                       endpoint: endpoint.absoluteString) : nil) else { return }
        // A key belongs to one profile: a different answer later is not trusted.
        if let known = record.username, known != username || record.tenant != tenant { return }
        record.username = username
        record.tenant = tenant
        try save(record)
    }

    /// Takes the device id from the server, which knows it for certain. Repairs
    /// a record that lost it, so push can register without a new sign-in.
    /// Never creates a record: that would start the key's state anew.
    func noteDevice(_ id: String?, endpoint: URL, fingerprint: String) throws {
        guard let id, UUID(uuidString: id) != nil, var record = try record(for: fingerprint) else { return }
        guard record.deviceID != id else { return }
        record.deviceID = id
        try save(record)
    }

    /// The state a new key of this profile continues: that of the key it
    /// replaces, else that of the profile's most recent key on this device.
    func scope(endpoint: URL, username: String, tenant: String?, replacing fingerprint: String?) throws -> String? {
        // Without the profile's storage name a reused user name could be
        // another person: such a sign-in starts anew.
        guard let tenant, !tenant.isEmpty else { return nil }
        let same = try all().filter {
            $0.endpoint == endpoint.absoluteString && $0.username == username && $0.tenant == tenant
        }
        return (same.last { $0.fingerprint == fingerprint } ?? same.last)?.accountScope
    }
}
