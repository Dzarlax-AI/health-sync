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
    /// Last good snapshot shown because the latest request failed.
    case cached(ScreenResponse, savedAt: Date)
    /// Failed with no snapshot: the current error state.
    case error
    /// `enabled:false` or 404: show the built-in screen.
    case legacy
    /// 401/403: the current access-error state.
    case accessDenied
    /// No configured account (or it changed away).
    case signedOut
}

nonisolated enum ScreenFetchResult: Sendable, Equatable {
    case response(ScreenPayload)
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
            && l.snapshot?.response == r.snapshot?.response && l.snapshot?.savedAt == r.snapshot?.savedAt
    }

    /// Read before starting a snapshot disk read; pass it back in `.snapshotLoaded`.
    func snapshotToken() -> (account: String?, generation: Int) { (account, epoch) }

    /// Starts a request. Its generation must come back with the result; every
    /// newer request, disable, access failure or account change makes it stale.
    mutating func beginRequest() -> Int {
        generation += 1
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
/// Two shared generations tell every live host whether its in-flight result is
/// still valid: one per account (access lost, account changed: everything of
/// that account is purged) and one per (account, screen key) (disabled or 404:
/// every params variant of that key is purged). Both are bumped by the purge
/// itself, so every purge path invalidates every host.
@MainActor
final class ScreenCache {
    static let shared = ScreenCache()
    static let maxSnapshotsPerAccount = 20

    private let baseURL: URL
    private let fileManager = FileManager.default
    private var accountGenerations: [String: Int] = [:]
    private var screenGenerations: [String: Int] = [:]

    init(baseURL: URL? = nil) {
        if let baseURL {
            self.baseURL = baseURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseURL = support.appendingPathComponent("screens", isDirectory: true)
        }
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
    }

    // MARK: Generations

    func generationToken(account: String, screen: String) -> ScreenGenerationToken {
        ScreenGenerationToken(account: account, screen: screen, accountGeneration: accountGenerations[account, default: 0],
                              screenGeneration: screenGenerations[account + "|" + screen, default: 0])
    }

    /// False once the account or the screen key was purged after the token was taken.
    func isCurrent(_ token: ScreenGenerationToken) -> Bool {
        token == generationToken(account: token.account, screen: token.screen)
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

    // MARK: Read / write

    /// The stored snapshot of this exact request identity, or nil. A file that
    /// was read and is corrupt or unusable is deleted.
    func load(account: String, screen: String, params: [String: String] = [:]) -> (response: ScreenResponse, savedAt: Date)? {
        guard var url = fileURL(account: account, screen: screen, params: params) else { return nil }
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
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let envelope = try? decoder.decode(Envelope.self, from: data),
              let response = try? JSONDecoder().decode(ScreenResponse.self, from: envelope.response),
              response.enabled,
              ScreenOutcome.classify(response, expectedKey: screen) != .failed else {
            try? fileManager.removeItem(at: url)
            return nil
        }
        return (response, envelope.savedAt)
    }

    /// Stores the raw bytes of a `.success` or `.empty` response under the
    /// identity (screen, echoed params when present, else `params`). A failed,
    /// disabled or undecodable response never overwrites the snapshot.
    @discardableResult
    func store(data: Data, account: String, screen: String, params: [String: String] = [:], savedAt: Date = Date()) -> Bool {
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
                                                   params: ScreenIdentity.canonicalParams(effective)))
            try file.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            if ScreenIdentity.canonicalParams(effective).isEmpty, let legacy = legacyFileURL(account: account, screen: screen) {
                try? fileManager.removeItem(at: legacy)
            }
            enforceLimit(account: account)
            return true
        } catch {
            return false
        }
    }

    /// Keeps the newest `maxSnapshotsPerAccount` files of the account by `savedAt`.
    private func enforceLimit(account: String) {
        let files = snapshotFiles(account: account)
        guard files.count > Self.maxSnapshotsPerAccount else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let dated: [(url: URL, savedAt: Date)] = files.compactMap { url in
            guard let data = try? Data(contentsOf: url), let envelope = try? decoder.decode(Envelope.self, from: data) else {
                try? fileManager.removeItem(at: url) // unreadable file: not a snapshot
                return nil
            }
            return (url, envelope.savedAt)
        }
        let excess = dated.count - Self.maxSnapshotsPerAccount
        guard excess > 0 else { return }
        for old in dated.sorted(by: { ($0.savedAt, $0.url.lastPathComponent) < ($1.savedAt, $1.url.lastPathComponent) }).prefix(excess) {
            try? fileManager.removeItem(at: old.url)
        }
    }

    /// Purges every params variant of the screen and invalidates the in-flight results of its hosts.
    func remove(account: String, screen: String) {
        screenGenerations[account + "|" + screen, default: 0] += 1
        guard Self.isSafeName(screen) else { return }
        for url in snapshotFiles(account: account) {
            let name = url.lastPathComponent
            if name == screen + ".json" || name.hasPrefix(screen + ".") { try? fileManager.removeItem(at: url) }
        }
    }

    /// Purges the whole account and invalidates the in-flight results of every host of it.
    func removeAll(account: String) {
        accountGenerations[account, default: 0] += 1
        guard let dir = accountDirectory(account) else { return }
        try? fileManager.removeItem(at: dir)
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
