import Foundation
import Testing
@testable import health_sync

@MainActor
struct ScreenCacheTests {
    private func makeCache() -> (ScreenCache, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("screen-cache-\(UUID().uuidString)", isDirectory: true)
        return (ScreenCache(baseURL: dir), dir)
    }

    /// Snapshot files of a screen: `<account>/<screen>.<hash>.json`, one per params variant.
    private func files(_ dir: URL, _ account: String, screen: String = "sleep") -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: dir.appendingPathComponent(account), includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.lastPathComponent.hasPrefix(screen + ".") && $0.pathExtension == "json" }
    }

    private let acct = ScreenCache.accountKey(forFingerprint: "a")
    private let other = ScreenCache.accountKey(forFingerprint: "b")
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: Disk

    @Test func storeLoadRoundTripKeepsBytesAndDate() throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = try ScreenFixture.data("sleep_full")
        #expect(cache.store(data: data, account: acct, screen: "sleep", savedAt: t0))
        let loaded = try #require(cache.load(account: acct, screen: "sleep"))
        #expect(loaded.response == (try ScreenFixture.response("sleep_full")))
        #expect(loaded.savedAt == t0)
        #expect(cache.load(account: other, screen: "sleep") == nil)
        #expect(files(dir, acct).count == 1)
        let excluded = try dir.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(excluded == true)
    }

    @Test func emptyResponseReplacesSnapshot() throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        cache.store(data: try ScreenFixture.data("sleep_full"), account: acct, screen: "sleep", savedAt: t0)
        #expect(cache.store(data: try ScreenFixture.data("sleep_empty"), account: acct, screen: "sleep", savedAt: t0 + 60))
        let loaded = try #require(cache.load(account: acct, screen: "sleep"))
        #expect(loaded.response.wireBlockCount == 0 && loaded.savedAt == t0 + 60)
    }

    @Test func failedDisabledAndUndecodableNeverOverwrite() throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        cache.store(data: try ScreenFixture.data("sleep_full"), account: acct, screen: "sleep", savedAt: t0)
        #expect(!cache.store(data: try ScreenFixture.data("client_all_unrenderable"), account: acct, screen: "sleep", savedAt: t0 + 5))
        #expect(!cache.store(data: try ScreenFixture.data("sleep_disabled"), account: acct, screen: "sleep", savedAt: t0 + 5))
        #expect(!cache.store(data: Data("not json".utf8), account: acct, screen: "sleep", savedAt: t0 + 5))
        #expect(!cache.store(data: try ScreenFixture.data("sleep_full"), account: acct, screen: "recovery", savedAt: t0 + 5))
        let loaded = try #require(cache.load(account: acct, screen: "sleep"))
        #expect(loaded.savedAt == t0 && loaded.response.renderableBlocks.count == 5)
    }

    @Test func corruptFileIsDeleted() throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        cache.store(data: try ScreenFixture.data("sleep_full"), account: acct, screen: "sleep")
        let file = try #require(files(dir, acct).first)
        try Data("{broken".utf8).write(to: file)
        #expect(cache.load(account: acct, screen: "sleep") == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func removeAndRemoveAll() throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = try ScreenFixture.data("sleep_full")
        cache.store(data: data, account: acct, screen: "sleep")
        cache.store(data: data, account: other, screen: "sleep")
        cache.remove(account: acct, screen: "sleep")
        #expect(cache.load(account: acct, screen: "sleep") == nil && cache.load(account: other, screen: "sleep") != nil)
        cache.store(data: data, account: acct, screen: "sleep")
        cache.removeAll(account: acct)
        #expect(cache.load(account: acct, screen: "sleep") == nil && cache.load(account: other, screen: "sleep") != nil)
    }

    @Test func unsafeNamesAreRejected() throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = try ScreenFixture.data("sleep_full")
        #expect(!cache.store(data: data, account: acct, screen: "../sleep"))
        #expect(!cache.store(data: data, account: "../x", screen: "sleep"))
    }

    @Test func offlineLoadNeedsNoServerLanguage() throws {
        // load() takes only the account key and the screen: it has no path to
        // ServerClient.serverLang(). The key comes from the local fingerprint.
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let key = ScreenCache.accountKey(forFingerprint: "https://h.example|secret")
        #expect(key.count == 64 && key == ScreenCache.accountKey(forFingerprint: "https://h.example|secret"))
        cache.store(data: try ScreenFixture.data("sleep_full"), account: key, screen: "sleep", savedAt: t0)
        let reopened = ScreenCache(baseURL: dir)
        #expect(reopened.load(account: key, screen: "sleep")?.response.lang == "ru")
    }

    // MARK: State machine

    private func payload(_ name: String, account: String? = nil) throws -> ScreenPayload {
        let data = try ScreenFixture.data(name)
        return ScreenPayload(response: try JSONDecoder().decode(ScreenResponse.self, from: data), data: data,
                             account: account ?? acct)
    }

    @Test func payloadOfAnotherAccountIsIgnored() throws {
        var m = machine()
        let g = m.beginRequest()
        let other = try payload("sleep_full", account: "other")
        #expect(m.reduce(.finished(generation: g, account: acct, result: .response(other), now: t0)).isEmpty)
        #expect(m.state == .loading)
    }

    @Test func diskReadStartedBeforeASuccessIsDropped() throws {
        var m = machine()
        let token = m.snapshotToken()
        let g = m.beginRequest()
        let fresh = try payload("sleep_full")
        m.reduce(.finished(generation: g, account: acct, result: .response(fresh), now: t0 + 60))
        let old = try payload("sleep_no_reference").response
        m.reduce(.snapshotLoaded(account: acct, generation: token.generation, response: old, savedAt: t0))
        let g2 = m.beginRequest()
        m.reduce(.finished(generation: g2, account: acct, result: .networkError, now: t0 + 120))
        #expect(m.state == .cached(fresh.response, savedAt: t0 + 60))
    }

    private func machine() -> ScreenLoadMachine { ScreenLoadMachine(screen: "sleep", account: acct) }

    @Test func successStoresAndShowsFresh() throws {
        var m = machine()
        let g = m.beginRequest()
        let p = try payload("sleep_full")
        let effects = m.reduce(.finished(generation: g, account: acct, result: .response(p), now: t0))
        #expect(m.state == .fresh(p.response))
        #expect(effects == [.store(p, account: acct, screen: "sleep", now: t0)])
    }

    @Test func emptyStoresAndShowsFresh() throws {
        var m = machine()
        let g = m.beginRequest()
        let p = try payload("sleep_empty")
        let effects = m.reduce(.finished(generation: g, account: acct, result: .response(p), now: t0))
        #expect(m.state == .fresh(p.response) && effects == [.store(p, account: acct, screen: "sleep", now: t0)])
    }

    @Test func failedOutcomeKeepsSnapshotOrErrors() throws {
        var m = machine()
        var g = m.beginRequest()
        let bad = try payload("client_all_unrenderable")
        #expect(m.reduce(.finished(generation: g, account: acct, result: .response(bad), now: t0)).isEmpty)
        #expect(m.state == .error)

        let snap = try payload("sleep_full")
        m.reduce(.snapshotLoaded(account: acct, generation: m.snapshotToken().generation, response: snap.response, savedAt: t0))
        #expect(m.state == .cached(snap.response, savedAt: t0))
        g = m.beginRequest()
        #expect(m.reduce(.finished(generation: g, account: acct, result: .response(bad), now: t0 + 9)).isEmpty)
        #expect(m.state == .cached(snap.response, savedAt: t0))
    }

    @Test func networkAnd5xxKeepSnapshotAfterFresh() throws {
        var m = machine()
        var g = m.beginRequest()
        let p = try payload("sleep_full")
        m.reduce(.finished(generation: g, account: acct, result: .response(p), now: t0))
        for result in [ScreenFetchResult.networkError, .httpError(500), .httpError(503)] {
            g = m.beginRequest()
            #expect(m.reduce(.finished(generation: g, account: acct, result: result, now: t0 + 10)).isEmpty)
            #expect(m.state == .cached(p.response, savedAt: t0))
        }
    }

    @Test func networkErrorWithoutSnapshotIsError() {
        var m = machine()
        let g = m.beginRequest()
        m.reduce(.finished(generation: g, account: acct, result: .networkError, now: t0))
        #expect(m.state == .error)
    }

    @Test func disabledAnd404RemoveSnapshotFromAnyState() throws {
        for from in 0..<3 {
            for useDisabled in [true, false] {
                var m = machine()
                if from >= 1 { m.reduce(.snapshotLoaded(account: acct, generation: m.snapshotToken().generation, response: try payload("sleep_full").response, savedAt: t0)) }
                var g = m.beginRequest()
                if from == 2 {
                    m.reduce(.finished(generation: g, account: acct, result: .response(try payload("sleep_full")), now: t0))
                    g = m.beginRequest()
                }
                let result: ScreenFetchResult = useDisabled ? .response(try payload("sleep_disabled")) : .httpError(404)
                let effects = m.reduce(.finished(generation: g, account: acct, result: result, now: t0 + 1))
                #expect(m.state == .legacy)
                #expect(effects == [.remove(account: acct, screen: "sleep")])
                #expect(m.snapshot == nil)
            }
        }
    }

    @Test func accessErrorRemovesAllOfTheAccount() throws {
        for code in [401, 403] {
            var m = machine()
            m.reduce(.snapshotLoaded(account: acct, generation: m.snapshotToken().generation, response: try payload("sleep_full").response, savedAt: t0))
            let g = m.beginRequest()
            let effects = m.reduce(.finished(generation: g, account: acct, result: .httpError(code), now: t0))
            #expect(m.state == .accessDenied && effects == [.removeAll(account: acct)])
        }
    }

    @Test func accountChangeRemovesOldAccountAndSignsOut() throws {
        var m = machine()
        m.reduce(.snapshotLoaded(account: acct, generation: m.snapshotToken().generation, response: try payload("sleep_full").response, savedAt: t0))
        #expect(m.reduce(.accountChanged(to: nil)) == [.removeAll(account: acct)])
        #expect(m.state == .signedOut)

        var n = machine()
        #expect(n.reduce(.accountChanged(to: other)) == [.removeAll(account: acct)])
        #expect(n.state == .loading && n.account == other)
    }

    @Test func lateResponseOfOlderGenerationIsIgnored() throws {
        var m = machine()
        let old = m.beginRequest()
        let new = m.beginRequest()
        let p = try payload("sleep_full")
        #expect(m.reduce(.finished(generation: old, account: acct, result: .response(p), now: t0)).isEmpty)
        #expect(m.state == .loading)
        #expect(m.reduce(.finished(generation: new, account: acct, result: .response(p), now: t0)) == [.store(p, account: acct, screen: "sleep", now: t0)])
    }

    @Test func lateResponseAfterDisableIsIgnored() throws {
        var m = machine()
        let slow = m.beginRequest()
        let fast = m.beginRequest()
        m.reduce(.finished(generation: fast, account: acct, result: .response(try payload("sleep_disabled")), now: t0))
        #expect(m.state == .legacy)
        let effects = m.reduce(.finished(generation: slow, account: acct, result: .response(try payload("sleep_full")), now: t0 + 1))
        #expect(effects.isEmpty && m.state == .legacy)
    }

    @Test func lateResponseAfterAccountChangeIsIgnored() throws {
        var m = machine()
        let g = m.beginRequest()
        m.reduce(.accountChanged(to: other))
        #expect(m.reduce(.finished(generation: g, account: acct, result: .response(try payload("sleep_full")), now: t0)).isEmpty)
        #expect(m.state == .loading)
        // Same generation number but the old account: still ignored.
        let g2 = m.beginRequest()
        #expect(m.reduce(.finished(generation: g2, account: acct, result: .httpError(403), now: t0)).isEmpty)
        #expect(m.state == .loading)
    }

    @Test func keyMismatchKeepsSnapshot() throws {
        var m = machine()
        let snap = try payload("sleep_full")
        m.reduce(.snapshotLoaded(account: acct, generation: m.snapshotToken().generation, response: snap.response, savedAt: t0))
        let g = m.beginRequest()
        let wrong = ScreenResponse(key: "recovery", enabled: true, hero: snap.response.hero, blocks: snap.response.blocks)
        #expect(m.reduce(.finished(generation: g, account: acct, result: .response(ScreenPayload(response: wrong, data: Data(), account: acct)), now: t0)).isEmpty)
        #expect(m.state == .cached(snap.response, savedAt: t0))
    }

    @Test func failedOutcomeNeverOverwritesOnDisk() throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        cache.store(data: try ScreenFixture.data("sleep_full"), account: acct, screen: "sleep", savedAt: t0)
        var m = machine()
        let loaded = try #require(cache.load(account: acct, screen: "sleep"))
        m.reduce(.snapshotLoaded(account: acct, generation: m.snapshotToken().generation, response: loaded.response, savedAt: loaded.savedAt))
        let g = m.beginRequest()
        let effects = m.reduce(.finished(generation: g, account: acct, result: .response(try payload("client_all_unrenderable")), now: t0 + 5))
        cache.perform(effects)
        #expect(cache.load(account: acct, screen: "sleep")?.savedAt == t0)
    }

    @Test func performAppliesRemoveEffects() throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = try ScreenFixture.data("sleep_full")
        cache.store(data: data, account: acct, screen: "sleep")
        cache.perform([.remove(account: acct, screen: "sleep")])
        #expect(cache.load(account: acct, screen: "sleep") == nil)
        cache.store(data: data, account: acct, screen: "sleep")
        cache.perform([.removeAll(account: acct)])
        #expect(cache.load(account: acct, screen: "sleep") == nil)
    }

    // MARK: Review fixes

    @Test func lateSnapshotLoadNeverRestoresContent() throws {
        let snap = try payload("sleep_full").response
        // After account change.
        var m = machine()
        let token = m.snapshotToken()
        m.reduce(.accountChanged(to: other))
        m.reduce(.snapshotLoaded(account: token.account ?? "", generation: token.generation, response: snap, savedAt: t0))
        #expect(m.state == .loading && m.snapshot == nil)
        // After 404 / 403 / disabled.
        for result in [ScreenFetchResult.httpError(404), .httpError(403), .response(try payload("sleep_disabled"))] {
            var n = machine()
            let t = n.snapshotToken()
            let g = n.beginRequest()
            n.reduce(.finished(generation: g, account: acct, result: result, now: t0))
            let before = n.state
            n.reduce(.snapshotLoaded(account: acct, generation: t.generation, response: snap, savedAt: t0))
            #expect(n.state == before && n.snapshot == nil)
        }
        // A request started meanwhile does not drop a valid snapshot.
        var k = machine()
        let t = k.snapshotToken()
        _ = k.beginRequest()
        k.reduce(.snapshotLoaded(account: acct, generation: t.generation, response: snap, savedAt: t0))
        #expect(k.snapshot?.response == snap)
    }

    @Test func storeEffectUsesItsOwnAccount() throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        var m = machine()
        let g = m.beginRequest()
        let effects = m.reduce(.finished(generation: g, account: acct, result: .response(try payload("sleep_full")), now: t0))
        m.reduce(.accountChanged(to: other)) // account moved on before the effects were applied
        cache.perform(effects)
        #expect(cache.load(account: acct, screen: "sleep") != nil)
        #expect(cache.load(account: other, screen: "sleep") == nil)
    }

    @Test func applyReducesAndPerformsSynchronously() throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        var m = machine()
        let g = m.beginRequest()
        cache.apply(.finished(generation: g, account: acct, result: .response(try payload("sleep_full")), now: t0), to: &m)
        #expect(cache.load(account: acct, screen: "sleep")?.savedAt == t0)
        let g2 = m.beginRequest()
        cache.apply(.finished(generation: g2, account: acct, result: .httpError(404), now: t0), to: &m)
        #expect(m.state == .legacy && cache.load(account: acct, screen: "sleep") == nil)
    }
}
