import AuthenticationServices
import Foundation
import Security
import Testing
@testable import health_sync

/// Synthetic keys and profiles only.
@MainActor
struct DeviceSignInTests {
    private let server = URL(string: "https://health.example.test")!
    private let deviceID = "11111111-2222-4333-8444-555555555555"

    /// A phone with a saved key and a server that answers sign-in requests.
    @MainActor
    private final class Phone {
        let keychain = FakeItems()
        var key: String? = "shared-a"
        let defaults: UserDefaults = {
            let defaults = UserDefaults(suiteName: "sign-in-\(UUID().uuidString)")!
            defaults.set("https://health.example.test", forKey: "serverURL")
            return defaults
        }()
        /// The address typed in Settings; the saved one is in `defaults`.
        var endpoint: URL? = URL(string: "https://health.example.test")!
        var tenant = "health_anna"
        var methods: Result<[String], Error> = .success(["browser", "manual"])
        /// The profile behind each key; a missing key answers 401.
        var profiles = ["shared-a": "anna", "hdk_new": "anna"]
        var token: DeviceToken
        var asked: [(URL, String)] = []
        var revoked: [String] = []
        var exchanged: [(code: String, verifier: String)] = []
        var page: URL?
        var failWrite = false
        var beforeExchange: () -> Void = {}
        lazy var records = AccountRecordStore(store: APIKeyStore(access: keychain, account: "records"))

        init(deviceID: String) {
            token = DeviceToken(apiKey: "hdk_new", username: "anna", scope: "full", deviceID: deviceID)
        }

        var signIn: DeviceSignIn {
            DeviceSignIn(
                methods: { _ in try self.methods.get() },
                exchange: { _, code, verifier in
                    self.beforeExchange()
                    self.exchanged.append((code, verifier))
                    return self.token
                },
                profile: { url, key in
                    self.asked.append((url, key))
                    guard let name = self.profiles[key] else { throw ServerError.http(401, nil) }
                    return (name, self.tenant)
                },
                revoke: { _, key in self.revoked.append(key) },
                connection: connection, records: records)
        }

        var connection: SavedConnection {
            SavedConnection(defaults: defaults, readKey: { self.key }, writeKey: {
                if self.failWrite, $0.hasPrefix("hdk_") { throw APIKeyError.failure(errSecIO) }
                self.key = $0.isEmpty ? nil : $0
            })
        }

        /// Answers as the server's page would, echoing the state it was given.
        func approve(_ page: URL) -> URL {
            self.page = page
            let state = URLComponents(url: page, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "state" }!.value!
            return URL(string: "com.dzarlax.health-sync://auth?code=one-time&state=\(state)")!
        }

        func run(access: String = "full", authenticate: ((URL) async throws -> URL)? = nil) async throws -> DeviceSignIn.Outcome {
            try await signIn.run(endpoint: endpoint!, access: access, deviceName: "Phone", language: "en",
                                 authenticate: authenticate ?? { self.approve($0) })
        }

        func snapshot() throws -> SyncConfiguration {
            try UserDefaultsSyncConfiguration(defaults: defaults, records: records, readAPIKey: { self.key }).snapshot()
        }
    }

    private func error(_ body: () async throws -> Void) async -> DeviceSignInError? {
        do { try await body(); return nil } catch { return error as? DeviceSignInError }
    }

    // MARK: The request

    @Test func requestMatchesTheServerContract() throws {
        // RFC 7636, appendix B.
        let request = DeviceSignInRequest(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", state: "s")
        #expect(request.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let url = try #require(request.authorizationURL(endpoint: URL(string: "https://example.test/base")!, access: "read",
                                                        deviceName: "A+B & C", language: "ru"))
        #expect(url.path == "/base/auth/device")
        #expect(url.query?.contains("name=A%2BB%20%26%20C") == true)
        let items = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value) })
        #expect(items["scope"] == "read" && items["lang"] == "ru" && items["code_challenge_method"] == "S256")
        #expect(!url.absoluteString.contains(request.verifier))
        #expect(request.authorizationURL(endpoint: URL(string: "http://example.test")!, access: "full",
                                         deviceName: "P", language: "en") == nil)
        let a = try DeviceSignInRequest(), b = try DeviceSignInRequest()
        #expect(a.verifier.count == 43 && a.verifier != b.verifier && a.state != b.state)
        #expect(DeviceSignInRequest.safeName("\n") == "iPhone")
        #expect(DeviceSignInRequest.safeName(String(repeating: "я", count: 80)).unicodeScalars.count == 64)
    }

    @Test(arguments: ["com.dzarlax.health-sync://auth?code=c&state=other",
                      "com.dzarlax.health-sync://auth?code=c", "com.dzarlax.health-sync://auth?state=s",
                      "com.dzarlax.health-sync://auth?code=&state=s", "com.dzarlax.health-sync://other?code=c&state=s",
                      "com.dzarlax.health-sync://auth?code=c&state=s&state=s", "https://auth?code=c&state=s"])
    func foreignCallbacksAreRefused(raw: String) {
        let request = DeviceSignInRequest(verifier: "v", state: "s")
        #expect(request.code(from: URL(string: raw)!) == nil)
        #expect(request.code(from: URL(string: "com.dzarlax.health-sync://auth?code=c&state=s")!) == "c")
    }

    // MARK: Replacing the key

    @Test func sameProfileContinuesItsStateAndAnotherOneStartsAnew() async throws {
        let phone = Phone(deviceID: deviceID)
        let before = try phone.snapshot()
        let outcome = try await phone.run()
        let after = try phone.snapshot()
        #expect(phone.key == "hdk_new" && outcome.apiKey == "hdk_new")
        #expect(after.fingerprint != before.fingerprint)
        #expect(after.accountScope == before.accountScope)
        #expect(after.deviceID == deviceID && before.deviceID == nil)
        // The shared key belongs to the profile, not to this phone.
        #expect(outcome.replaced == nil && phone.revoked.isEmpty)

        phone.token = DeviceToken(apiKey: "hdk_b", username: "boris", scope: "full", deviceID: deviceID)
        phone.profiles["hdk_b"] = "boris"
        let second = try await phone.run()
        let other = try phone.snapshot()
        #expect(other.accountScope != before.accountScope && other.accountScope == other.fingerprint)
        #expect(second.replaced?.key == "hdk_new" && second.replaced?.endpoint == server)
    }

    @Test func revokedKeyStillContinuesAKnownProfile() async throws {
        let phone = Phone(deviceID: deviceID)
        let scope = try phone.snapshot().accountScope
        _ = try await phone.run()
        phone.profiles["hdk_new"] = nil // Revoked on the website.
        phone.profiles["hdk_next"] = "anna"
        phone.token = DeviceToken(apiKey: "hdk_next", username: "anna", scope: "full", deviceID: deviceID)
        _ = try await phone.run()
        #expect(try phone.snapshot().accountScope == scope)

        // Signed out, then in again: the same state goes on.
        phone.key = nil
        phone.profiles["hdk_third"] = "anna"
        phone.token = DeviceToken(apiKey: "hdk_third", username: "anna", scope: "full", deviceID: deviceID)
        _ = try await phone.run()
        #expect(try phone.snapshot().accountScope == scope)
    }

    @Test func unknownPreviousProfileStopsBeforeTheBrowser() async {
        let phone = Phone(deviceID: deviceID)
        phone.profiles["shared-a"] = nil
        #expect(await error { _ = try await phone.run() } == .previousProfileUnknown)
        #expect(phone.page == nil && phone.key == "shared-a")
    }

    @Test func keyOfAnotherServerIsNeverSentToANewOne() async throws {
        let phone = Phone(deviceID: deviceID)
        // The app was updated and has no record of the shared key yet.
        phone.endpoint = URL(string: "https://other.example.test")!
        phone.profiles["hdk_other"] = "anna"
        phone.token = DeviceToken(apiKey: "hdk_other", username: "anna", scope: "full", deviceID: deviceID)
        _ = await error { _ = try await phone.run { _ in throw ASWebAuthenticationSessionError(.canceledLogin) } }
        #expect(phone.asked.isEmpty && phone.connection.endpoint == server && phone.key == "shared-a")
        phone.failWrite = true
        #expect(await error { _ = try await phone.run() } == .notSaved)
        #expect(phone.connection.endpoint == server && phone.key == "shared-a")
        phone.failWrite = false
        phone.asked = []
        _ = try await phone.run()
        #expect(phone.asked.map(\.1) == ["hdk_other"])
        let config = try phone.snapshot()
        #expect(config.endpoint == phone.endpoint && config.accountScope == config.fingerprint)

        // Back to the first server: the replaced key is revoked where it was issued.
        phone.endpoint = server
        phone.token = DeviceToken(apiKey: "hdk_new", username: "anna", scope: "full", deviceID: deviceID)
        #expect(try await phone.run().replaced?.endpoint.host() == "other.example.test")
    }

    @Test func sameNameOfAnotherProfileDoesNotInheritState() async throws {
        let phone = Phone(deviceID: deviceID)
        _ = try await phone.run()
        phone.profiles["hdk_new"] = nil
        phone.tenant = "health_other"
        phone.profiles["hdk_b"] = "anna"
        phone.token = DeviceToken(apiKey: "hdk_b", username: "anna", scope: "full", deviceID: deviceID)
        _ = try await phone.run()
        let config = try phone.snapshot()
        #expect(config.accountScope == config.fingerprint)
        #expect(try phone.records.scope(endpoint: server, username: "anna", tenant: nil, replacing: nil) == nil)
    }

    @Test func everyFailureKeepsThePreviousKey() async throws {
        func phone(_ change: (Phone) -> Void) -> Phone { let p = Phone(deviceID: deviceID); change(p); return p }

        let manualOnly = phone { $0.methods = .success(["manual"]) }
        #expect(await error { _ = try await manualOnly.run() } == .unsupported)
        let offline = phone { $0.methods = .failure(URLError(.notConnectedToInternet)) }
        #expect(await error { _ = try await offline.run() } == .unreachable)
        let cancelled = phone { _ in }
        #expect(await error {
            _ = try await cancelled.run { _ in throw ASWebAuthenticationSessionError(.canceledLogin) }
        } == .cancelled)
        let forged = phone { _ in }
        #expect(await error {
            _ = try await forged.run { _ in URL(string: "com.dzarlax.health-sync://auth?code=x&state=forged")! }
        } == .rejected)
        #expect(forged.exchanged.isEmpty)
        for p in [manualOnly, offline, cancelled, forged] { #expect(p.key == "shared-a" && p.revoked.isEmpty) }

        // From here on a key was issued, so it is revoked as well.
        let wrongProfile = phone { $0.profiles["hdk_new"] = "boris" }
        #expect(await error { _ = try await wrongProfile.run() } == .notVerified)
        let wrongScope = phone { $0.token = DeviceToken(apiKey: "hdk_new", username: "anna", scope: "read", deviceID: self.deviceID) }
        #expect(await error { _ = try await wrongScope.run() } == .notVerified)
        let notWritten = phone { $0.failWrite = true }
        #expect(await error { _ = try await notWritten.run() } == .notSaved)
        for p in [wrongProfile, wrongScope, notWritten] { #expect(p.key == "shared-a" && p.revoked == ["hdk_new"]) }
        #expect(try notWritten.snapshot().deviceID == nil)

        let switched = phone { p in p.beforeExchange = { p.key = "typed-meanwhile" } }
        #expect(await error { _ = try await switched.run() } == .configurationChanged)
        #expect(switched.key == "typed-meanwhile" && switched.revoked == ["hdk_new"])
    }

    @Test func viewOnlyAsksForReadAccess() async throws {
        let phone = Phone(deviceID: deviceID)
        phone.token = DeviceToken(apiKey: "hdk_new", username: "anna", scope: "read", deviceID: deviceID)
        _ = try await phone.run(access: "read")
        #expect(phone.page?.query?.contains("scope=read") == true)
        #expect(try phone.records.all().last?.access == "read")
    }

    // MARK: Records

    @Test func lockedRecordsNeverLookLikeANewAccount() throws {
        let phone = Phone(deviceID: deviceID)
        phone.keychain.status = errSecInteractionNotAllowed
        #expect(throws: APIKeyError.locked) { _ = try phone.snapshot() }
    }

    @Test func recordsSurviveARelaunchAndHoldNoKey() async throws {
        let phone = Phone(deviceID: deviceID)
        _ = try await phone.run()
        let relaunched = AccountRecordStore(store: APIKeyStore(access: phone.keychain, account: "records"))
        #expect(try relaunched.all() == phone.records.all())
        let text = String(decoding: try #require(phone.keychain.items["records"]), as: UTF8.self)
        #expect(!text.contains("hdk_") && !text.contains("shared-a"))
    }

    @Test func serverRepairsALostDeviceID() async throws {
        let phone = Phone(deviceID: deviceID)
        _ = try await phone.run()
        let fingerprint = try phone.snapshot().fingerprint
        var lost = try #require(try phone.records.record(for: fingerprint))
        lost.deviceID = nil
        try phone.records.save(lost)
        #expect(try phone.snapshot().deviceID == nil)
        try phone.records.noteDevice("not-a-uuid", endpoint: server, fingerprint: fingerprint)
        #expect(try phone.snapshot().deviceID == nil)
        try phone.records.noteDevice(deviceID, endpoint: server, fingerprint: fingerprint)
        let repaired = try phone.snapshot()
        #expect(repaired.deviceID == deviceID && repaired.accountScope != repaired.fingerprint)
    }

    @Test func deviceKeyWithoutItsRecordWaitsInsteadOfStartingAnew() async throws {
        let phone = Phone(deviceID: deviceID)
        _ = try await phone.run()
        let before = try phone.snapshot()
        let saved = phone.keychain.items["records"]
        phone.keychain.items["records"] = nil
        let fresh = AccountRecordStore(store: APIKeyStore(access: phone.keychain, account: "records"))
        phone.records = fresh
        #expect(throws: APIKeyError.self) { _ = try phone.snapshot() }
        // Neither answer from the server may create a record for it.
        try fresh.noteProfile("anna", tenant: "health_anna", endpoint: server, fingerprint: before.fingerprint, create: false)
        try fresh.noteDevice(deviceID, endpoint: server, fingerprint: before.fingerprint)
        #expect(phone.keychain.items["records"] == nil)
        // The empty answer was not remembered: the records come back.
        phone.keychain.items["records"] = saved
        #expect(try phone.snapshot() == before)
    }

    @Test func learningTheProfileDoesNotChangeTheConfiguration() throws {
        // A sync in progress compares whole configurations.
        let phone = Phone(deviceID: deviceID)
        let before = try phone.snapshot()
        try phone.records.noteProfile("anna", tenant: "health_anna", endpoint: server, fingerprint: before.fingerprint)
        #expect(try phone.snapshot() == before)
    }
}

@MainActor
private final class FakeItems: KeychainAccess {
    var items: [String: Data] = [:]
    var status = errSecSuccess

    private func account(_ query: [CFString: Any]) -> String { query[kSecAttrAccount] as! String }
    func copy(_ query: [CFString: Any]) -> (OSStatus, Any?) {
        guard status == errSecSuccess else { return (status, nil) }
        return items[account(query)].map { (errSecSuccess, $0) } ?? (errSecItemNotFound, nil)
    }
    func update(_ query: [CFString: Any], attributes: [CFString: Any]) -> OSStatus {
        guard status == errSecSuccess else { return status }
        guard items[account(query)] != nil else { return errSecItemNotFound }
        items[account(query)] = attributes[kSecValueData] as? Data
        return errSecSuccess
    }
    func add(_ attributes: [CFString: Any]) -> OSStatus {
        items[account(attributes)] = attributes[kSecValueData] as? Data
        return status
    }
    func delete(_ query: [CFString: Any]) -> OSStatus {
        items.removeValue(forKey: account(query)) == nil ? errSecItemNotFound : errSecSuccess
    }
}
