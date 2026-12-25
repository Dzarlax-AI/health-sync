import CryptoKit
import Foundation

// On-device snapshot of server-driven screens plus the pure load state machine
// (plan docs/ai-plans/2026-12-11-server-driven-blocks.md §7).

// MARK: - Load state machine

nonisolated enum ScreenLoadState: Sendable, Equatable {
    /// A request is in flight and there is nothing to show yet.
    case loading
    /// Server response, shown as is.
    case fresh(ScreenResponse)
    /// Stored content shown during refresh or after a failure.
    case cached(ScreenResponse, savedAt: Date)
    /// Failed with no snapshot: the current error state.
    case error
    /// `enabled:false` or the server's own 404: show the built-in screen.
    case legacy
    /// 401/403: the current access-error state.
    case accessDenied
    /// No configured account (or it changed away).
    case signedOut
}

nonisolated enum ScreenFetchResult: Sendable, Equatable {
    case response(ScreenPayload)
    /// 404 only when the server itself sent it, see `ServerError.isMissingScreen`.
    case httpError(Int)
    /// Transport failure, timeout, decode failure of the whole body.
    case networkError
}

nonisolated enum ScreenLoadEvent: Sendable, Equatable {
    /// A snapshot was read from disk at start.
    /// Bind to `snapshotToken()` read before the disk read; ignored if the account or epoch moved on.
    case snapshotLoaded(account: String, generation: Int, response: ScreenResponse, savedAt: Date)
    case finished(generation: Int, account: String, result: ScreenFetchResult, now: Date)
    /// The configured account changed (nil: signed out). Carries no generation: it always applies.
    case accountChanged(to: String?)
    /// Another host purged this account (access lost) or this screen key (disabled): the in-memory
    /// content is gone with the disk copy and every request in flight is stale.
    case invalidated
}

nonisolated enum ScreenEffect: Sendable, Equatable {
    case store(ScreenPayload, account: String, screen: String, now: Date)
    case remove(account: String, screen: String)
    case removeAll(account: String)
}

/// Pure value type: tests drive it with events and check state plus effects.
/// v1 has one screen (`sleep`), so one machine per account. With several
/// screens an account-wide purge (401/403) must also invalidate the other
/// screens' machines.
nonisolated struct ScreenLoadMachine: Sendable, Equatable {
    let screen: String
    private(set) var account: String?
    private(set) var state: ScreenLoadState
    // Reading a stored screen is normal on launch. Only a failed request
    // for the current generation warrants a retry banner.
    private var failedGeneration: Int?
    var refreshFailed: Bool { failedGeneration == generation }
    private(set) var generation = 0
    /// Bumped by everything that invalidates stored content (account change, disable, access denied).
    /// A new request does not bump it, so a disk read that overlaps `beginRequest` still lands.
    private(set) var epoch = 0
    private(set) var snapshot: (response: ScreenResponse, savedAt: Date)?

    init(screen: String, account: String?) {
        self.screen = screen
        self.account = account
        self.state = account == nil ? .signedOut : .loading
    }

    static func == (l: Self, r: Self) -> Bool {
        l.screen == r.screen && l.account == r.account && l.state == r.state && l.generation == r.generation && l.epoch == r.epoch
            && l.refreshFailed == r.refreshFailed
            && l.snapshot?.response == r.snapshot?.response && l.snapshot?.savedAt == r.snapshot?.savedAt
    }

    /// Read before starting a snapshot disk read; pass it back in `.snapshotLoaded`.
    func snapshotToken() -> (account: String?, generation: Int) { (account, epoch) }

    /// Starts a request. Its generation must come back with the result; every
    /// newer request, disable, access failure or account change makes it stale.
    mutating func beginRequest(quiet: Bool = false) -> Int {
        let keepBanner = quiet && refreshFailed
        generation += 1
        if keepBanner { failedGeneration = generation }
        if quiet { return generation }
        if snapshot == nil, state != .legacy, state != .accessDenied, state != .signedOut { state = .loading }
        if state == .legacy || state == .accessDenied { state = snapshot.map { .cached($0.response, savedAt: $0.savedAt) } ?? .loading }
        return generation
    }

    /// Effects must be applied synchronously on the MainActor right after this
    /// call, in the same turn (no `await` between), see `ScreenCache.apply`.
    @discardableResult
    mutating func reduce(_ event: ScreenLoadEvent) -> [ScreenEffect] {
        switch event {
        case .snapshotLoaded(let acct, let gen, let response, let savedAt):
            guard account != nil, acct == account, gen == epoch else { return [] }
            snapshot = (response, savedAt)
            if case .fresh = state { return [] }
            state = .cached(response, savedAt: savedAt)
            return []

        case .accountChanged(let new):
            guard new != account else { return [] }
            let old = account
            account = new
            generation += 1
            epoch += 1
            snapshot = nil
            state = new == nil ? .signedOut : .loading
            return old.map { [.removeAll(account: $0)] } ?? []

        case .invalidated:
            generation += 1
            epoch += 1
            snapshot = nil
            switch state {
            case .fresh, .cached: state = .loading
            default: break
            }
            return []

        case .finished(let gen, let acct, let result, let now):
            // A late answer of an older request, or of another account, changes nothing.
            guard gen == generation, acct == account else { return [] }
            switch result {
            case .httpError(404):
                return disable(acct)
            case .httpError(401), .httpError(403):
                generation += 1
                epoch += 1
                snapshot = nil
                state = .accessDenied
                return [.removeAll(account: acct)]
            case .httpError, .networkError:
                return fallback()
            case .response(let payload):
                // The payload names the account it was requested for.
                guard payload.account == acct else { return [] }
                let response = payload.response
                if response.key == screen, !response.enabled { return disable(acct) }
                switch ScreenOutcome.classify(response, expectedKey: screen) {
                case .success, .empty:
                    // Disk reads started before this answer are older: drop them.
                    epoch += 1
                    failedGeneration = nil
                    snapshot = (response, now)
                    state = .fresh(response)
                    return [.store(payload, account: acct, screen: screen, now: now)]
                case .failed:
                    return fallback()
                }
            }
        }
    }

    private mutating func disable(_ acct: String) -> [ScreenEffect] {
        generation += 1
        epoch += 1
        snapshot = nil
        state = .legacy
        return [.remove(account: acct, screen: screen)]
    }

    private mutating func fallback() -> [ScreenEffect] {
        failedGeneration = generation
        if let snapshot {
            state = .cached(snapshot.response, savedAt: snapshot.savedAt)
        } else {
            state = .error
        }
        return []
    }
}

// MARK: - Request identity

/// A stored copy is named by the screen key plus its normalized parameters:
/// `screen?k=v&k=v`, parameters sorted by name, names and values percent-encoded.
nonisolated enum ScreenIdentity {
    private static let allowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    /// `k=v&k=v`, sorted, empty keys and values left out.
    static func canonicalParams(_ params: [String: String]) -> String {
        params.filter { !$0.key.isEmpty && !$0.value.isEmpty }
            .sorted { $0.key < $1.key }
            .map { "\(encode($0.key))=\(encode($0.value))" }
            .joined(separator: "&")
    }

    static func identity(screen: String, params: [String: String]) -> String {
        screen + "?" + canonicalParams(params)
    }

    /// Params that name the stored copy: what the response echoes, else what was requested.
    static func effectiveParams(echoed: [String: String]?, requested: [String: String]) -> [String: String] {
        echoed ?? requested
    }

    /// SHA-256 hex of (account key, identity): the file name stem.
    static func diskKey(account: String, screen: String, params: [String: String]) -> String {
        let input = account + "\n" + identity(screen: screen, params: params)
        return SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

/// Snapshot of the two shared generations a request started under.
nonisolated struct ScreenGenerationToken: Sendable, Equatable {
    let account: String
    let screen: String
    let accountGeneration: Int
    let screenGeneration: Int
}

// MARK: - Disk cache

/// One snapshot per (account key, screen key, normalized params):
/// `Application Support/screens/<accountKey>/<screen>.<sha256(account, identity)>.json`.
/// At most `maxSnapshotsPerAccount` per account; the oldest by `savedAt` goes first.
/// Never talks to the network and never needs the server language, so a cold
/// offline start finds its snapshot.
///
/// Invalidation does not depend on deleting files. Two persisted epochs (one
/// per account, one per (account, screen key)) are bumped by every purge and
/// written to `invalidations.json`; every snapshot records the epochs it was
/// stored under and `load` rejects one that is older than either. A purge
/// whose file deletion fails therefore still hides the snapshot, and the
/// deletion is retried lazily. The same epochs are the generations that tell
/// every live host whether its in-flight result is still valid, and a purge is
/// announced to every host so it can clear its in-memory copy at once.
@MainActor
final class ScreenCache {
    static let shared = ScreenCache()
    static let maxSnapshotsPerAccount = 20

    private let baseURL: URL
    private let fileManager = FileManager.default
    private let readFile: (URL) throws -> Data
    private let removeFile: (URL) throws -> Void
    private let writeFile: (Data, URL) throws -> Void

    private struct Invalidations: Codable {
        var accounts: [String: Int] = [:]
        var screens: [String: Int] = [:]
        /// Every epoch is at least this. A ledger that had to be rebuilt starts with a floor above
        /// any epoch a stored snapshot can carry, which logically purges them all.
        var floor: Int?
    }
    private var invalidations = Invalidations()
    /// The in-memory ledger has changes that are not on disk. While true the cache is blocked:
    /// `load` finds nothing and `store` does nothing, and every operation retries the write.
    private var ledgerDirty = false
    var isBlocked: Bool { ledgerDirty }

    private struct Observer {
        weak var owner: AnyObject?
        let handler: @MainActor (_ account: String, _ screen: String?) -> Void
    }
    private var observers: [Observer] = []

    /// Request sequence issued per (account, screen); newest success accepted per (account, effective identity).
    private var issued: [String: Int] = [:]
    private var accepted: [String: Int] = [:]

    init(baseURL: URL? = nil,
         readFile: @escaping (URL) throws -> Data = { try Data(contentsOf: $0) },
         removeFile: @escaping (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) },
         writeFile: @escaping (Data, URL) throws -> Void = { data, url in
             try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
             try data.write(to: url, options: .atomic)
         }) {
        if let baseURL {
            self.baseURL = baseURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseURL = support.appendingPathComponent("screens", isDirectory: true)
        }
        self.readFile = readFile
        self.removeFile = removeFile
        self.writeFile = writeFile
        let ledger = self.baseURL.appendingPathComponent("invalidations.json")
        if FileManager.default.fileExists(atPath: ledger.path) {
            if let data = try? readFile(ledger), let stored = try? JSONDecoder().decode(Invalidations.self, from: data) {
                invalidations = stored
            } else {
                // Unreadable or corrupt: fail closed. Rebuild the ledger above every epoch a snapshot can carry.
                invalidations = Invalidations(floor: max(Int(Date().timeIntervalSince1970), 1))
                ledgerDirty = true
                persistInvalidations()
            }
        }
        // No ledger at all is a clean start: every epoch is 0.
    }

    /// SHA-256 hex of the account fingerprint: the directory name.
    nonisolated static func accountKey(forFingerprint fingerprint: String) -> String {
        SHA256.hash(data: Data(fingerprint.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private struct Envelope: Codable {
        let savedAt: Date
        /// Raw last good response bytes (base64 in JSON).
        let response: Data
        /// Identity of the copy. Absent in files written before parameters existed (sleep, no params).
        var screen: String?
        var params: String?
        /// Invalidation epochs the copy was stored under; absent means 0.
        var accountEpoch: Int?
        var screenEpoch: Int?
    }

    // MARK: Generations (persisted epochs)

    private func screenKey(_ account: String, _ screen: String) -> String { account + "|" + screen }

    private func accountEpoch(_ account: String) -> Int {
        max(invalidations.accounts[account, default: 0], invalidations.floor ?? 0)
    }

    private func screenEpoch(_ account: String, _ screen: String) -> Int {
        max(invalidations.screens[screenKey(account, screen), default: 0], invalidations.floor ?? 0)
    }

    func generationToken(account: String, screen: String) -> ScreenGenerationToken {
        ScreenGenerationToken(account: account, screen: screen,
                              accountGeneration: accountEpoch(account), screenGeneration: screenEpoch(account, screen))
    }

    /// False once the account or the screen key was purged after the token was taken.
    func isCurrent(_ token: ScreenGenerationToken) -> Bool {
        token == generationToken(account: token.account, screen: token.screen)
    }

    /// Writes the ledger. A failure leaves the cache blocked until a later operation succeeds in writing it.
    @discardableResult
    private func persistInvalidations() -> Bool {
        guard let data = try? JSONEncoder().encode(invalidations),
              (try? writeFile(data, baseURL.appendingPathComponent("invalidations.json"))) != nil else {
            ledgerDirty = true
            return false
        }
        ledgerDirty = false
        return true
    }

    private func retryLedgerIfNeeded() {
        if ledgerDirty { persistInvalidations() }
    }

    /// Calls `handler(account, screen)` after every purge (`screen` nil: the whole account) for as long as `owner` lives.
    func observePurges(owner: AnyObject, _ handler: @escaping @MainActor (_ account: String, _ screen: String?) -> Void) {
        observers.removeAll { $0.owner == nil }
        observers.append(Observer(owner: owner, handler: handler))
    }

    private func notify(account: String, screen: String?) {
        for observer in observers where observer.owner != nil { observer.handler(account, screen) }
    }

    // MARK: Request sequence

    /// A new request of this screen: one monotonic sequence per (account, screen), shared by all params.
    func beginRequest(account: String, screen: String) -> Int {
        let id = screenKey(account, screen)
        let next = issued[id, default: 0] + 1
        issued[id] = next
        return next
    }

    /// Accepts a validated success (renderable or empty) of an account that is current. It is accepted only if
    /// its sequence is higher than the last one accepted for the same effective storage identity
    /// (the echoed params, else the requested ones). Failed outcomes never reach this.
    func acceptSuccess(sequence: Int, account: String, screen: String, effectiveParams: [String: String]) -> Bool {
        let id = account + "|" + ScreenIdentity.identity(screen: screen, params: effectiveParams)
        guard sequence > accepted[id, default: 0] else { return false }
        accepted[id] = sequence
        return true
    }

    // MARK: Paths

    private func accountDirectory(_ account: String) -> URL? {
        guard Self.isSafeName(account) else { return nil }
        return baseURL.appendingPathComponent(account, isDirectory: true)
    }

    private func fileURL(account: String, screen: String, params: [String: String]) -> URL? {
        guard Self.isSafeName(screen), let dir = accountDirectory(account) else { return nil }
        let key = ScreenIdentity.diskKey(account: account, screen: screen, params: params)
        return dir.appendingPathComponent("\(screen).\(key).json")
    }

    /// The file a no-params snapshot had before parameters existed.
    private func legacyFileURL(account: String, screen: String) -> URL? {
        guard Self.isSafeName(screen), let dir = accountDirectory(account) else { return nil }
        return dir.appendingPathComponent(screen + ".json")
    }

    private static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-" }
    }

    private func snapshotFiles(account: String) -> [URL] {
        guard let dir = accountDirectory(account),
              let files = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return files.filter { $0.pathExtension == "json" }
    }

    private func isStale(_ envelope: Envelope, account: String, screen: String) -> Bool {
        (envelope.accountEpoch ?? 0) < accountEpoch(account) || (envelope.screenEpoch ?? 0) < screenEpoch(account, screen)
    }

    // MARK: Read / write

    /// The stored snapshot of this exact request identity, or nil. A file that
    /// was read and is corrupt, unusable or older than a purge is deleted.
    func load(account: String, screen: String, params: [String: String] = [:]) -> (response: ScreenResponse, savedAt: Date)? {
        retryLedgerIfNeeded()
        guard !ledgerDirty, var url = fileURL(account: account, screen: screen, params: params) else { return nil }
        if !fileManager.fileExists(atPath: url.path) {
            // Pre-parameter layout: only the no-params copy of a screen.
            guard ScreenIdentity.canonicalParams(params).isEmpty, let legacy = legacyFileURL(account: account, screen: screen),
                  fileManager.fileExists(atPath: legacy.path) else { return nil }
            url = legacy
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // A read failure (for example before first unlock) is not corruption:
        // keep the file for the next attempt.
        guard let data = try? readFile(url) else { return nil }
        guard let envelope = try? decoder.decode(Envelope.self, from: data),
              let response = try? JSONDecoder().decode(ScreenResponse.self, from: envelope.response),
              response.enabled,
              ScreenOutcome.classify(response, expectedKey: screen) != .failed else {
            try? removeFile(url)
            return nil
        }
        if isStale(envelope, account: account, screen: screen) {
            try? removeFile(url) // retried lazily when an earlier purge could not delete it
            return nil
        }
        return (response, envelope.savedAt)
    }

    /// Stores the raw bytes of a `.success` or `.empty` response under the
    /// identity (screen, echoed params when present, else `params`). A failed,
    /// disabled or undecodable response never overwrites the snapshot.
    @discardableResult
    func store(data: Data, account: String, screen: String, params: [String: String] = [:], savedAt: Date = Date()) -> Bool {
        retryLedgerIfNeeded()
        guard !ledgerDirty else { return false }
        guard let response = try? JSONDecoder().decode(ScreenResponse.self, from: data), response.enabled else { return false }
        switch ScreenOutcome.classify(response, expectedKey: screen) {
        case .failed: return false
        case .success, .empty: break
        }
        let effective = ScreenIdentity.effectiveParams(echoed: response.params, requested: params)
        guard let url = fileURL(account: account, screen: screen, params: effective) else { return false }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try prepareDirectories(for: url.deletingLastPathComponent())
            let file = try encoder.encode(Envelope(savedAt: savedAt, response: data, screen: screen,
                                                   params: ScreenIdentity.canonicalParams(effective),
                                                   accountEpoch: accountEpoch(account), screenEpoch: screenEpoch(account, screen)))
            try file.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            if ScreenIdentity.canonicalParams(effective).isEmpty, let legacy = legacyFileURL(account: account, screen: screen) {
                try? removeFile(legacy)
            }
            enforceLimit(account: account)
            return true
        } catch {
            return false
        }
    }

    /// Keeps the newest `maxSnapshotsPerAccount` files of the account by `savedAt`.
    /// A file that cannot be read stays untouched and is not counted (its age is unknown);
    /// a file that was read and is corrupt or older than a purge is deleted.
    private func enforceLimit(account: String) {
        let files = snapshotFiles(account: account)
        guard files.count > Self.maxSnapshotsPerAccount else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var dated: [(url: URL, savedAt: Date)] = []
        for url in files {
            guard let data = try? readFile(url) else { continue }
            guard let envelope = try? decoder.decode(Envelope.self, from: data) else {
                try? removeFile(url)
                continue
            }
            let screen = envelope.screen ?? String(url.lastPathComponent.split(separator: ".").first ?? "")
            if isStale(envelope, account: account, screen: screen) {
                try? removeFile(url)
                continue
            }
            dated.append((url, envelope.savedAt))
        }
        let excess = dated.count - Self.maxSnapshotsPerAccount
        guard excess > 0 else { return }
        for old in dated.sorted(by: { ($0.savedAt, $0.url.lastPathComponent) < ($1.savedAt, $1.url.lastPathComponent) }).prefix(excess) {
            try? removeFile(old.url)
        }
    }

    /// Purges every params variant of the screen. The persisted epoch hides the
    /// copies even if a file cannot be deleted; every host of the key is told.
    /// Returns false when the ledger could not be written: the cache is then blocked
    /// (nothing is loaded or stored) and the write is retried by the next operation.
    @discardableResult
    func remove(account: String, screen: String) -> Bool {
        retryLedgerIfNeeded()
        invalidations.screens[screenKey(account, screen), default: 0] = screenEpoch(account, screen) + 1
        let persisted = persistInvalidations()
        if Self.isSafeName(screen) {
            for url in snapshotFiles(account: account) {
                let name = url.lastPathComponent
                if name == screen + ".json" || name.hasPrefix(screen + ".") { try? removeFile(url) }
            }
        }
        notify(account: account, screen: screen)
        return persisted
    }

    /// Purges the whole account; every host of it is told.
    @discardableResult
    func removeAll(account: String) -> Bool {
        retryLedgerIfNeeded()
        invalidations.accounts[account, default: 0] = accountEpoch(account) + 1
        let persisted = persistInvalidations()
        if let dir = accountDirectory(account) { try? removeFile(dir) }
        notify(account: account, screen: nil)
        return persisted
    }

    /// Applies the effects of `ScreenLoadMachine.reduce`, each with the account
    /// and screen it carries. Call synchronously on the MainActor right after
    /// `reduce`, in the same turn (no `await` between).
    func perform(_ effects: [ScreenEffect]) {
        for effect in effects {
            switch effect {
            case .store(let payload, let account, let screen, let now):
                store(data: payload.data, account: account, screen: screen, params: payload.requestParams, savedAt: now)
            case .remove(let account, let screen): remove(account: account, screen: screen)
            case .removeAll(let account): removeAll(account: account)
            }
        }
    }

    /// `reduce` plus `perform` in one synchronous call.
    @discardableResult
    func apply(_ event: ScreenLoadEvent, to machine: inout ScreenLoadMachine) -> [ScreenEffect] {
        let effects = machine.reduce(event)
        perform(effects)
        return effects
    }

    private func prepareDirectories(for accountDir: URL) throws {
        try fileManager.createDirectory(at: accountDir, withIntermediateDirectories: true)
        var base = baseURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? base.setResourceValues(values)
    }
}
