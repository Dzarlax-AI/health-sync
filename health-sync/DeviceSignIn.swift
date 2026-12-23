import AuthenticationServices
import CryptoKit
import Foundation
import Security

/// Keys the server issues to one device through browser sign-in. A shared
/// profile key, typed by hand, has no prefix.
enum DeviceKey {
    nonisolated static func matches(_ key: String) -> Bool { key.hasPrefix("hdk_") }
}

/// The answer of `POST /api/auth/token`. Holds the key: never log or show it.
struct DeviceToken: Decodable {
    let apiKey: String
    let username: String
    let scope: String
    let deviceID: String

    enum CodingKeys: String, CodingKey {
        case apiKey = "api_key", username, scope, deviceID = "device_id"
    }
}

enum DeviceSignInError: LocalizedError, Equatable {
    case cancelled, invalidURL, unsupported, unreachable, previousProfileUnknown
    case rejected, notVerified, configurationChanged, notSaved

    var errorDescription: String? {
        switch self {
        case .cancelled: nil
        case .invalidURL: String(localized: "Enter a server address that starts with https://.")
        case .unsupported: String(localized: "This server does not support browser sign-in. Use an API key.")
        case .unreachable: String(localized: "Could not reach the server. Check the address and your internet connection.")
        case .previousProfileUnknown: String(localized: "The app could not check the current key, so it cannot tell whose data is waiting to be sent. Try again. To start over, sign out, then sign in again.")
        case .rejected: String(localized: "The server did not confirm the sign-in. Try again.")
        case .notVerified: String(localized: "The new key did not pass the check. Your previous connection has not changed.")
        case .configurationChanged: String(localized: "The connection settings changed during sign-in. Try again.")
        case .notSaved: String(localized: "Unable to save API key")
        }
    }
}

/// One sign-in attempt: the PKCE pair and the state that ties the browser's
/// answer to this request. Lives in memory only.
struct DeviceSignInRequest {
    static let callbackScheme = "com.dzarlax.health-sync"

    let verifier: String
    let state: String

    init() throws {
        verifier = try Self.random()
        state = try Self.random()
    }

    init(verifier: String, state: String) {
        self.verifier = verifier
        self.state = state
    }

    private static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw DeviceSignInError.rejected
        }
        return base64URL(Data(bytes))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    var challenge: String { Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }

    func authorizationURL(endpoint: URL, access: String, deviceName: String, language: String) -> URL? {
        guard endpoint.scheme == "https",
              var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return nil }
        components.path += "/auth/device"
        components.queryItems = [
            .init(name: "challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state), .init(name: "name", value: Self.safeName(deviceName)),
            .init(name: "scope", value: access), .init(name: "lang", value: language),
        ]
        // A plain "+" in a query means a space to the server.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    /// The server allows 1–64 characters (Unicode scalars) without controls.
    static func safeName(_ raw: String) -> String {
        let scalars = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(64)
        let name = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "iPhone" : name
    }

    /// The one-time code, only from the exact callback of this request.
    func code(from callback: URL) -> String? {
        guard let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == Self.callbackScheme, parts.host == "auth" else { return nil }
        let items = parts.queryItems ?? []
        let states = items.filter { $0.name == "state" }, codes = items.filter { $0.name == "code" }
        guard states.count == 1, states[0].value == state, codes.count == 1,
              let code = codes[0].value, !code.isEmpty else { return nil }
        return code
    }
}

/// Signs this device in through the server's page and replaces the saved key.
///
/// The previous key stays in place until the new one has been received and
/// checked. The same profile on the same server keeps its sync state.
@MainActor
struct DeviceSignIn {
    var methods: (URL) async throws -> [String] = { try await ServerClient.shared.authMethods(endpoint: $0) }
    var exchange: (URL, String, String) async throws -> DeviceToken = {
        try await ServerClient.shared.exchangeDeviceCode(endpoint: $0, code: $1, verifier: $2)
    }
    var profile: (URL, String) async throws -> (username: String?, tenant: String?) = {
        let settings = try await ServerClient.shared.userSettings(endpoint: $0, apiKey: $1)
        return (settings.username, settings.tenant)
    }
    var revoke: (URL, String) async throws -> Void = {
        try await ServerClient.shared.revokeCurrentDevice(endpoint: $0, apiKey: $1)
    }
    var connection = SavedConnection()
    var records: AccountRecordStore = .shared

    struct Outcome {
        let apiKey: String
        /// The replaced device key with its server, to be revoked once the app
        /// has switched to the new one. A shared key is never revoked.
        var replaced: (endpoint: URL, key: String)?
    }

    func run(endpoint: URL, access: String, deviceName: String, language: String,
             authenticate: (URL) async throws -> URL) async throws -> Outcome {
        let request = try DeviceSignInRequest()
        guard let page = request.authorizationURL(endpoint: endpoint, access: access,
                                                  deviceName: deviceName, language: language) else {
            throw DeviceSignInError.invalidURL
        }
        // Read before any wait: a pair saved meanwhile must stop this sign-in.
        let oldKey = try savedKey()
        let oldEndpoint = connection.endpoint
        let available: [String]
        do { available = try await methods(endpoint) } catch { throw DeviceSignInError.unreachable }
        guard available.contains("browser") else { throw DeviceSignInError.unsupported }

        // The key of another server is never sent to this one.
        if let oldKey, oldEndpoint == endpoint {
            try await learnProfile(of: oldKey, endpoint: endpoint)
        }

        let callback: URL
        do { callback = try await authenticate(page) }
        catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin { throw DeviceSignInError.cancelled }
        catch is CancellationError { throw DeviceSignInError.cancelled }
        catch { throw DeviceSignInError.rejected }
        guard let code = request.code(from: callback) else { throw DeviceSignInError.rejected }

        let token: DeviceToken
        do { token = try await exchange(endpoint, code, request.verifier) } catch { throw DeviceSignInError.rejected }
        do {
            return try await adopt(token, endpoint: endpoint, access: access, oldKey: oldKey, oldEndpoint: oldEndpoint)
        } catch {
            // The key was issued but will not be used.
            try? await revoke(endpoint, token.apiKey)
            throw error
        }
    }

    private func adopt(_ token: DeviceToken, endpoint: URL, access: String,
                       oldKey: String?, oldEndpoint: URL?) async throws -> Outcome {
        guard DeviceKey.matches(token.apiKey), token.scope == access, !token.username.isEmpty,
              UUID(uuidString: token.deviceID) != nil,
              let owner = try? await profile(endpoint, token.apiKey), owner.username == token.username else {
            throw DeviceSignInError.notVerified
        }
        guard !Task.isCancelled else { throw DeviceSignInError.cancelled }
        guard connection.endpoint == oldEndpoint, try savedKey() == oldKey else {
            throw DeviceSignInError.configurationChanged
        }
        let fingerprint = UserDefaultsSyncConfiguration.fingerprint(endpoint: endpoint, apiKey: token.apiKey)
        let previous = oldKey.map { UserDefaultsSyncConfiguration.fingerprint(endpoint: endpoint, apiKey: $0) }
        do {
            let scope = try records.scope(endpoint: endpoint, username: token.username,
                                          tenant: owner.tenant, replacing: previous)
            // The record goes first: the new key must never be read without it,
            // or its state would look like a new account's and start empty.
            try records.save(AccountRecord(fingerprint: fingerprint, accountScope: scope ?? fingerprint,
                                           endpoint: endpoint.absoluteString, username: token.username, tenant: owner.tenant,
                                           deviceID: token.deviceID, access: token.scope))
            try connection.replace(url: endpoint.absoluteString, key: token.apiKey)
        } catch { throw DeviceSignInError.notSaved }
        var outcome = Outcome(apiKey: token.apiKey, replaced: nil)
        if let oldKey, let oldEndpoint, DeviceKey.matches(oldKey) { outcome.replaced = (oldEndpoint, oldKey) }
        return outcome
    }

    private func savedKey() throws -> String? {
        do { return try connection.key() } catch { throw DeviceSignInError.notSaved }
    }

    /// Finds out whose state is on this device before its key is replaced. A
    /// refused or unreachable key falls back to what the server said earlier.
    private func learnProfile(of key: String, endpoint: URL) async throws {
        let fingerprint = UserDefaultsSyncConfiguration.fingerprint(endpoint: endpoint, apiKey: key)
        let owner = try? await profile(endpoint, key)
        do {
            try records.noteProfile(owner?.username, tenant: owner?.tenant, endpoint: endpoint, fingerprint: fingerprint)
            guard try records.record(for: fingerprint)?.username != nil else { throw DeviceSignInError.previousProfileUnknown }
        } catch let error as DeviceSignInError { throw error }
        catch { throw DeviceSignInError.notSaved }
    }
}
