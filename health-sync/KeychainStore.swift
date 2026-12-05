import Foundation
import Security

enum APIKeyError: Error, Equatable {
    case locked
    case failure(OSStatus)
}

@MainActor
protocol KeychainAccess {
    func copy(_ query: [CFString: Any]) -> (OSStatus, Any?)
    func update(_ query: [CFString: Any], attributes: [CFString: Any]) -> OSStatus
    func add(_ attributes: [CFString: Any]) -> OSStatus
    func delete(_ query: [CFString: Any]) -> OSStatus
}

@MainActor
private struct SystemKeychainAccess: KeychainAccess {
    func copy(_ query: [CFString: Any]) -> (OSStatus, Any?) {
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result)
    }
    func update(_ query: [CFString: Any], attributes: [CFString: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }
    func add(_ attributes: [CFString: Any]) -> OSStatus { SecItemAdd(attributes as CFDictionary, nil) }
    func delete(_ query: [CFString: Any]) -> OSStatus { SecItemDelete(query as CFDictionary) }
}

@MainActor
final class APIKeyStore {
    private let access: KeychainAccess
    // Preserve the existing item's identity during migration.
    private let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrAccount: "health-sync.api-key"]

    init(access: KeychainAccess) { self.access = access }

    func read() throws -> String? {
        let (status, result) = access.copy(query.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 })
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw APIKeyError.failure(errSecDecode)
        }
        return value
    }

    func write(_ value: String) throws {
        guard !value.isEmpty else {
            let status = access.delete(query)
            if status != errSecItemNotFound { try check(status) }
            return
        }
        let attributes: [CFString: Any] = [kSecValueData: Data(value.utf8),
                                         kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = access.update(query, attributes: attributes)
        if status == errSecItemNotFound { try check(access.add(query.merging(attributes) { $1 })) }
        else { try check(status) }
    }

    /// No delete/reinsert and no secret read. A failed update remains retryable.
    func migrateAccessibility() throws {
        let (status, result) = access.copy(query.merging([kSecReturnAttributes: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 })
        if status == errSecItemNotFound { return }
        try check(status)
        let attributes = result as? [CFString: Any]
        if attributes?[kSecAttrAccessible] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String { return }
        try check(access.update(query, attributes: [kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]))
    }

    private func check(_ status: OSStatus) throws {
        if status == errSecInteractionNotAllowed { throw APIKeyError.locked }
        guard status == errSecSuccess else { throw APIKeyError.failure(status) }
    }
}

@MainActor
enum KeychainStore {
    static let shared = APIKeyStore(access: SystemKeychainAccess())
    /// The device-only writer marker for one journal partition. It survives
    /// a reinstall, so a recreated journal keeps the same enrollment.
    static func sleepCandidateEnrollment(partition: String) throws -> UUID {
        let access = SystemKeychainAccess()
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrAccount: "health-sync.sleep-writer." + partition
        ]
        let (status, result) = access.copy(query.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 })
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, let text = String(data: data, encoding: .utf8),
                  let enrollment = UUID(uuidString: text) else { throw APIKeyError.failure(errSecDecode) }
            return enrollment
        case errSecItemNotFound:
            let enrollment = UUID()
            let added = access.add(query.merging([
                kSecValueData: Data(enrollment.uuidString.utf8),
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]) { $1 })
            guard added == errSecSuccess else { throw APIKeyError.failure(added) }
            return enrollment
        case errSecInteractionNotAllowed: throw APIKeyError.locked
        default: throw APIKeyError.failure(status)
        }
    }

    /// The journal must belong to the enrollment in the device-only marker.
    /// A lost journal may be recreated for the same enrollment: candidate IDs
    /// are stable, so the server answers already accepted nights with a
    /// conflict instead of storing a second copy.
    static func confirmSleepCandidateEnrollment(partition: String, enrollment: UUID, create: Bool) throws -> Bool {
        let access = SystemKeychainAccess()
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrAccount: "health-sync.sleep-writer." + partition
        ]
        let (status, result) = access.copy(query.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 })
        let expected = Data(enrollment.uuidString.utf8)
        switch status {
        case errSecSuccess:
            return result as? Data == expected
        case errSecItemNotFound where create:
            let added = access.add(query.merging([
                kSecValueData: expected,
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]) { $1 })
            guard added == errSecSuccess else { throw APIKeyError.failure(added) }
            return true
        case errSecItemNotFound: return false
        default: throw APIKeyError.failure(status)
        }
    }

    /// Convenience for foreground display. Sync uses the throwing accessor.
    static var apiKey: String? { try? shared.read() }
}
