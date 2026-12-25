import Foundation
import Testing
@testable import health_sync

@MainActor
struct ServerScreenHostTests {
    private let acct = ScreenCache.accountKey(forFingerprint: "a")
    private let other = ScreenCache.accountKey(forFingerprint: "b")
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeCache() -> (ScreenCache, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("host-\(UUID().uuidString)", isDirectory: true)
        return (ScreenCache(baseURL: dir), dir)
    }

    private let defaults = UserDefaults(suiteName: "host-\(UUID().uuidString)")!

    private final class Box {
        var account: String?
        var fetches: [[String: String]] = []
        var next: @MainActor ([String: String]) async throws -> ScreenPayload = { _ in throw URLError(.notConnectedToInternet) }
        /// Gate for a request that must stay in flight.
        var continuation: CheckedContinuation<Void, Never>?
        var inFlight = false
    }

    private func host(_ cache: ScreenCache, _ box: Box, key: String = "sleep", params: [String: String] = [:],
                      intervals: IntervalLog? = nil) -> ServerScreenHost {
        ServerScreenHost(key: key, params: params, cache: cache,
                         fetch: { p in box.fetches.append(p); return try await box.next(p) },
                         accountKey: { box.account }, now: { Date(timeIntervalSince1970: 1_800_000_000) },
                         defaults: defaults,
                         sleeper: { seconds in
                             intervals?.values.append(seconds)
                             throw CancellationError()
                         })
    }

    private final class IntervalLog { var values: [TimeInterval] = [] }

    /// A v2 response of the `sleep` key (fixture `v2_catalog_all`) with chosen echoed params and hint.
    private func v2Data(days: String?, refresh: Int? = nil) throws -> Data {
        var d = try #require(JSONSerialization.jsonObject(with: ScreenFixture.data("v2_catalog_all")) as? [String: Any])
        if let days { d["params"] = ["days": days] } else { d.removeValue(forKey: "params") }
        if let refresh { d["refresh_after_seconds"] = refresh }
        return try JSONSerialization.data(withJSONObject: d)
    }

    private func payload(_ data: Data, account: String, params: [String: String] = [:]) throws -> ScreenPayload {
        ScreenPayload(response: try JSONDecoder().decode(ScreenResponse.self, from: data), data: data, account: account, requestParams: params)
    }

    private func files(_ dir: URL, _ account: String) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir.appendingPathComponent(account), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
    }

    /// Waits until the host's request is out (its fetch closure suspended).
    private func waitInFlight(_ box: Box) async {
        for _ in 0..<200 where !box.inFlight { await Task.yield() }
    }

    // MARK: Identity

    @Test func hostsOfOneKeyKeepSeparateSnapshotsPerParams() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = Box(); box.account = acct
        box.next = { p in try self.payload(try self.v2Data(days: p["days"]), account: self.acct, params: p) }
        let h7 = host(cache, box, params: ["days": "7"]), h30 = host(cache, box, params: ["days": "30"])
        await h7.refresh(); await h30.refresh()
        #expect(files(dir, acct).count == 2)
        #expect(box.fetches == [["days": "7"], ["days": "30"]])
        // Reopened offline: each identity finds its own copy and nothing else.
        box.next = { _ in throw URLError(.notConnectedToInternet) }
        let again7 = host(cache, box, params: ["days": "7"]), again90 = host(cache, box, params: ["days": "90"])
        again7.start(); again90.start()
        #expect(again7.renderable != nil && again90.renderable == nil)
        #expect(again7.content?.params == ["days": "7"])
    }

    @Test func identityUsesTheEchoedParamsWhenPresent() throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Requested days=7, the server normalized it to 30.
        #expect(cache.store(data: try v2Data(days: "30"), account: acct, screen: "sleep", params: ["days": "7"], savedAt: t0))
        #expect(cache.load(account: acct, screen: "sleep", params: ["days": "30"])?.savedAt == t0)
        #expect(cache.load(account: acct, screen: "sleep", params: ["days": "7"]) == nil)
        #expect(cache.load(account: acct, screen: "sleep") == nil)
        // No echo: the requested params name the copy.
        #expect(cache.store(data: try v2Data(days: nil), account: acct, screen: "sleep", params: ["days": "7"], savedAt: t0))
        #expect(cache.load(account: acct, screen: "sleep", params: ["days": "7"]) != nil)
        // Parameter order never matters.
        #expect(ScreenIdentity.canonicalParams(["b": "2", "a": "1"]) == "a=1&b=2")
        #expect(ScreenIdentity.canonicalParams(["a": "x&y"]) == "a=x%26y")
    }

    @Test func removeScreenPurgesEveryVariantOfThatKeyOnly() throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sleep = try ScreenFixture.data("sleep_full"), today = try ScreenFixture.data("v2_today_ring_row_hero")
        cache.store(data: sleep, account: acct, screen: "sleep", params: ["days": "7"])
        cache.store(data: sleep, account: acct, screen: "sleep", params: ["days": "30"])
        cache.store(data: sleep, account: acct, screen: "sleep")
        cache.store(data: today, account: acct, screen: "today")
        cache.store(data: sleep, account: other, screen: "sleep")
        cache.remove(account: acct, screen: "sleep")
        #expect(cache.load(account: acct, screen: "sleep", params: ["days": "7"]) == nil)
        #expect(cache.load(account: acct, screen: "sleep", params: ["days": "30"]) == nil)
        #expect(cache.load(account: acct, screen: "sleep") == nil)
        #expect(cache.load(account: acct, screen: "today") != nil)
        #expect(cache.load(account: other, screen: "sleep") != nil)
    }

    @Test func aSnapshotOfTheOldLayoutStillLoadsAndIsReplaced() throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = try ScreenFixture.data("sleep_full")
        let accountDir = dir.appendingPathComponent(acct)
        try FileManager.default.createDirectory(at: accountDir, withIntermediateDirectories: true)
        let legacy = accountDir.appendingPathComponent("sleep.json")
        let envelope: [String: Any] = ["savedAt": "2027-01-15T08:00:00Z", "response": data.base64EncodedString()]
        try JSONSerialization.data(withJSONObject: envelope).write(to: legacy)
        #expect(cache.load(account: acct, screen: "sleep") != nil)
        #expect(cache.load(account: acct, screen: "sleep", params: ["days": "7"]) == nil)
        cache.store(data: data, account: acct, screen: "sleep", savedAt: t0)
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        #expect(cache.load(account: acct, screen: "sleep")?.savedAt == t0)
    }

    // MARK: Limit

    @Test func moreThan20SnapshotsEvictTheOldest() throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = try ScreenFixture.data("sleep_full")
        for i in 0..<21 {
            #expect(cache.store(data: data, account: acct, screen: "sleep", params: ["n": String(i)], savedAt: t0 + Double(i)))
        }
        #expect(files(dir, acct).count == ScreenCache.maxSnapshotsPerAccount)
        #expect(cache.load(account: acct, screen: "sleep", params: ["n": "0"]) == nil)
        for i in 1..<21 { #expect(cache.load(account: acct, screen: "sleep", params: ["n": String(i)]) != nil, "n=\(i)") }
        // Another account has its own budget.
        cache.store(data: data, account: other, screen: "sleep", params: ["n": "0"], savedAt: t0 - 100)
        #expect(files(dir, other).count == 1 && files(dir, acct).count == 20)
        // Re-storing an identity replaces it, it never grows the count.
        cache.store(data: data, account: acct, screen: "sleep", params: ["n": "5"], savedAt: t0 + 99)
        #expect(files(dir, acct).count == 20)
    }

    // MARK: Generations with live hosts

    @Test func lateOlderResponseAfterADisableIsDiscarded() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let slow = Box(); slow.account = acct
        let fast = Box(); fast.account = acct
        let late = try payload(try v2Data(days: "7"), account: acct, params: ["days": "7"])
        var calls = 0
        slow.next = { _ in
            calls += 1
            if calls > 1 { throw URLError(.notConnectedToInternet) } // the re-sync request of the stale host
            slow.inFlight = true
            await withCheckedContinuation { slow.continuation = $0 }
            return late
        }
        fast.next = { _ in try self.payload(try ScreenFixture.data("sleep_disabled"), account: self.acct, params: ["days": "30"]) }
        let a = host(cache, slow, params: ["days": "7"]), b = host(cache, fast, params: ["days": "30"])
        a.start(); b.start()
        let running = Task { await a.refresh() }
        await waitInFlight(slow)
        #expect(slow.inFlight)
        await b.refresh() // the screen is switched off
        #expect(b.state == .legacy)
        slow.continuation?.resume()
        await running.value
        // The older success was not stored, not shown.
        #expect(a.renderable == nil)
        #expect(files(dir, acct).isEmpty)
        // Reopening offline shows nothing for any params variant.
        for days in ["7", "30", "90"] {
            let reopened = host(cache, fast, params: ["days": days])
            fast.next = { _ in throw URLError(.notConnectedToInternet) }
            reopened.start()
            #expect(reopened.renderable == nil, "days=\(days)")
        }
    }

    @Test func disableDropsEveryVariantOnDiskAndInTheOtherHosts() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = Box(); box.account = acct
        box.next = { p in try self.payload(try self.v2Data(days: p["days"]), account: self.acct, params: p) }
        let a = host(cache, box, params: ["days": "7"]), b = host(cache, box, params: ["days": "30"])
        await a.refresh(); await b.refresh()
        #expect(a.isShowingServerScreen && b.isShowingServerScreen && files(dir, acct).count == 2)
        box.next = { p in try self.payload(try ScreenFixture.data("sleep_disabled"), account: self.acct, params: p) }
        await b.refresh()
        #expect(b.state == .legacy && !b.isShowingServerScreen)
        #expect(files(dir, acct).isEmpty)
        // The other host drops its in-memory copy at once, without start() or refresh().
        #expect(a.renderable == nil)
    }

    @Test func accessLostPurgesTheAccountAndStalesEveryHost() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a1 = Box(); a1.account = acct
        let denied = Box(); denied.account = acct
        let late = try payload(try v2Data(days: "7"), account: acct, params: ["days": "7"])
        var calls = 0
        a1.next = { _ in
            calls += 1
            if calls > 1 { throw ServerError.http(403, nil) }
            a1.inFlight = true
            await withCheckedContinuation { a1.continuation = $0 }
            return late
        }
        denied.next = { _ in throw ServerError.http(403, nil) }
        // A stored copy of a third screen of the same account goes too.
        cache.store(data: try ScreenFixture.data("v2_today_ring_row_hero"), account: acct, screen: "today", savedAt: t0)
        let a = host(cache, a1, params: ["days": "7"]), b = host(cache, denied, key: "today")
        let running = Task { await a.refresh() }
        await waitInFlight(a1)
        await b.refresh()
        #expect(b.state == .accessDenied)
        a1.continuation?.resume()
        await running.value
        #expect(a.renderable == nil && a.state == .accessDenied)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(acct).path))
    }

    @Test func accountChangePurgesEverythingOfTheOldAccount() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = Box(); box.account = acct
        box.next = { p in try self.payload(try self.v2Data(days: p["days"]), account: self.acct, params: p) }
        let a = host(cache, box, params: ["days": "7"]), b = host(cache, box, params: ["days": "30"])
        await a.refresh(); await b.refresh()
        #expect(files(dir, acct).count == 2)
        box.account = other
        await a.refresh()
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(acct).path))
        #expect(a.machine.account == other)
        // The second host follows at its next look; a recreated host purges from the persisted key.
        let fresh = host(cache, box, params: ["days": "30"])
        fresh.start()
        #expect(fresh.renderable == nil)
        b.start()
        #expect(b.renderable == nil && b.machine.account == other)
    }

    // MARK: Behaviour

    @Test func isShowingServerScreenFollowsTheState() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = Box(); box.account = acct
        let h = host(cache, box, key: "today")
        #expect(!h.isShowingServerScreen && h.content == nil && h.cachedSavedAt == nil)
        box.next = { p in try self.payload(try ScreenFixture.data("v2_today_ring_row_hero"), account: self.acct, params: p) }
        await h.refresh()
        #expect(h.isShowingServerScreen && h.cachedSavedAt == nil && h.content?.key == "today")
        box.next = { _ in throw URLError(.cancelled) }
        await h.refresh()
        #expect(h.isShowingServerScreen && h.cachedSavedAt == nil)
        box.next = { _ in throw URLError(.timedOut) }
        await h.refresh()
        #expect(h.isShowingServerScreen && h.cachedSavedAt == t0)
        // The proxy while the server is being updated.
        box.next = { _ in throw ServerError.http(404, "404 page not found\n") }
        await h.refresh()
        #expect(h.isShowingServerScreen && h.cachedSavedAt == t0)
        #expect(cache.load(account: acct, screen: "today") != nil)
        box.next = { _ in throw ServerError.http(404, #"{"error":"unknown screen key"}"#) }
        await h.refresh()
        #expect(!h.isShowingServerScreen && h.state == .legacy)
    }

    @Test func refreshHintIsClampedAndTheLoopEndsWithTheTask() async throws {
        for (hint, expected) in [(5, 30.0), (120, 120.0), (5000, 900.0)] {
            let (cache, dir) = makeCache()
            defer { try? FileManager.default.removeItem(at: dir) }
            let box = Box(); box.account = acct
            box.next = { p in try self.payload(try self.v2Data(days: nil, refresh: hint), account: self.acct, params: p) }
            let log = IntervalLog()
            await host(cache, box, intervals: log).run()
            #expect(log.values == [expected], "hint \(hint)")
            #expect(box.fetches.count == 1) // the sleeper cancelled the loop before a second request
        }
        // No usable hint: no wait at all.
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = Box(); box.account = acct
        box.next = { p in try self.payload(try self.v2Data(days: nil, refresh: 0), account: self.acct, params: p) }
        let log = IntervalLog()
        await host(cache, box, intervals: log).run()
        #expect(log.values == [] && box.fetches.count == 1)
    }

    @Test func quietHostRefreshCannotSupersedeAUserLoadOrRetryOverIt() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = Box()
        box.account = acct
        let screen = host(cache, box)
        let value = try payload(v2Data(days: nil, refresh: 120), account: acct)
        box.next = { _ in
            box.next = { _ in throw URLError(.timedOut) }
            await screen.refresh(quiet: true)
            return value
        }
        await screen.refresh()
        #expect(box.fetches.count == 1 && screen.content == value.response)

        box.next = { _ in
            box.next = { _ in throw ServerError.http(403, nil) }
            await screen.refresh()
            return value
        }
        await screen.refresh(quiet: true)
        #expect(box.fetches.count == 3 && screen.state == .accessDenied)
    }

    @Test func quietHostPublishesFailuresWithoutContentAndPermanentFailuresWithContent() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = Box()
        box.account = acct
        let screen = host(cache, box)
        await screen.refresh(quiet: true)
        #expect(screen.state == .error && screen.refreshFailed)
        let empty = try payload(ScreenFixture.data("sleep_empty"), account: acct)
        box.next = { _ in empty }
        await screen.refresh()
        box.next = { _ in throw URLError(.timedOut) }
        await screen.refresh(quiet: true)
        #expect(screen.content == empty.response && screen.refreshFailed)
        let value = try payload(v2Data(days: nil), account: acct)
        box.next = { _ in value }
        await screen.refresh()
        box.next = { _ in throw ServerError.decode("invalid", sample: "") }
        await screen.refresh(quiet: true)
        #expect(screen.content == value.response && screen.refreshFailed)
        box.next = { _ in throw ServerError.missingConfig }
        await screen.refresh(quiet: true)
        #expect(screen.state == .signedOut && screen.content == nil)
    }

    @Test func viewerOwnsTheTimerAndQuietFailuresKeepTheScreen() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = Box()
        box.account = acct
        let value = try payload(v2Data(days: nil, refresh: 120), account: acct)
        let log = IntervalLog()
        let screen = host(cache, box, intervals: log)
        box.next = { _ in value }
        await screen.run(poll: false)
        #expect(log.values.isEmpty && box.fetches.count == 1)
        box.next = { _ in throw ServerError.http(503, nil) }
        await screen.refresh(quiet: true)
        #expect(screen.state == .fresh(value.response) && !screen.refreshFailed)
        await screen.refresh()
        #expect(screen.refreshFailed)
        await screen.refresh(quiet: true)
        #expect(screen.refreshFailed)
        box.next = { _ in value }
        await screen.refresh(quiet: true)
        #expect(!screen.refreshFailed)
        box.next = { _ in throw ServerError.http(403, nil) }
        await screen.refresh(quiet: true)
        #expect(!screen.isShowingServerScreen)
    }

    @Test func requestsCarryTheNormalizedParams() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = Box(); box.account = acct
        let h = host(cache, box, key: "trends", params: ["days": "30", "empty": ""])
        await h.refresh()
        #expect(h.params == ["days": "30"] && box.fetches == [["days": "30"]])
    }

    // MARK: Review fixes

    @Test func aPurgeClearsEveryLiveHostImmediately() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = Box(); box.account = acct
        box.next = { p in try self.payload(try self.v2Data(days: p["days"]), account: self.acct, params: p) }
        let a = host(cache, box, params: ["days": "7"]), b = host(cache, box, params: ["days": "30"])
        let today = host(cache, box, key: "today")
        await a.refresh(); await b.refresh()
        #expect(a.renderable != nil && b.renderable != nil)
        // 404 of another params variant switches the screen off for every variant.
        box.next = { _ in throw ServerError.http(404, #"{"error":"unknown screen key"}"#) }
        await b.refresh()
        #expect(a.renderable == nil && b.renderable == nil)
        // 403 clears every screen of the account.
        box.next = { p in try self.payload(try self.v2Data(days: p["days"]), account: self.acct, params: p) }
        await a.refresh()
        box.next = { _ in throw ServerError.http(403, nil) }
        await today.refresh()
        #expect(a.renderable == nil && today.state == .accessDenied)
    }

    @Test func aFailureAfterAnAccountSwitchShowsNothingOfTheOldAccount() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = Box(); box.account = acct
        box.next = { p in try self.payload(try self.v2Data(days: nil), account: self.acct, params: p) }
        let h = host(cache, box)
        await h.refresh()
        #expect(h.renderable != nil && files(dir, acct).count == 1)
        // The credentials switch to B while the request is out; it then fails on the transport.
        box.next = { _ in box.account = self.other; throw URLError(.notConnectedToInternet) }
        await h.refresh()
        #expect(h.renderable == nil && h.machine.account == other)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(acct).path))
        // A success of the old account arriving after the switch is discarded too.
        let h2 = host(cache, box, params: ["days": "7"])
        box.account = acct
        await h2.refresh() // A again, with a failing fetch: nothing stored
        box.next = { p in box.account = self.other; return try self.payload(try self.v2Data(days: nil), account: self.acct, params: p) }
        await h2.refresh()
        #expect(h2.renderable == nil && files(dir, acct).isEmpty)
    }

    @Test func anOlderResponseOfTheSameIdentityNeverReplacesANewerOne() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = Box(); first.account = acct
        let second = Box(); second.account = acct
        let older = try payload(try v2Data(days: nil, refresh: 60), account: acct)
        let newer = try payload(try v2Data(days: nil, refresh: 90), account: acct)
        first.next = { _ in
            first.inFlight = true
            await withCheckedContinuation { first.continuation = $0 }
            return older
        }
        second.next = { _ in newer }
        let x = host(cache, first), y = host(cache, second)
        let running = Task { await x.refresh() }
        await waitInFlight(first)
        await y.refresh() // the second request finishes first
        #expect(y.content?.refreshAfterSeconds == 90)
        first.continuation?.resume()
        await running.value
        // Disk and both displays keep the newer answer.
        #expect(cache.load(account: acct, screen: "sleep", params: [:])?.response.refreshAfterSeconds == 90)
        #expect(y.content?.refreshAfterSeconds == 90 && x.content?.refreshAfterSeconds == 90)
        #expect(files(dir, acct).count == 1)
    }

    @Test func aPurgeSurvivesFailedFileDeletion() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("host-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = try ScreenFixture.data("sleep_full")
        let stuck = ScreenCache(baseURL: dir, removeFile: { _ in throw CocoaError(.fileWriteNoPermission) })
        stuck.store(data: data, account: acct, screen: "sleep", params: ["days": "7"], savedAt: t0)
        stuck.store(data: data, account: acct, screen: "sleep", savedAt: t0)
        stuck.store(data: data, account: other, screen: "sleep", savedAt: t0)
        stuck.remove(account: acct, screen: "sleep") // the disable could not delete anything
        #expect(files(dir, acct).count == 2)
        // A fresh process, with working file operations, still shows nothing and cleans up lazily.
        let reopened = ScreenCache(baseURL: dir)
        #expect(reopened.load(account: acct, screen: "sleep") == nil)
        #expect(reopened.load(account: acct, screen: "sleep", params: ["days": "7"]) == nil)
        #expect(files(dir, acct).isEmpty)
        #expect(reopened.load(account: other, screen: "sleep") != nil)
        // A copy stored after the purge is valid again.
        #expect(reopened.store(data: data, account: acct, screen: "sleep", savedAt: t0 + 5))
        #expect(ScreenCache(baseURL: dir).load(account: acct, screen: "sleep")?.savedAt == t0 + 5)

        // Same for a whole-account purge, seen by a host that opens offline.
        let stuck2 = ScreenCache(baseURL: dir, removeFile: { _ in throw CocoaError(.fileWriteNoPermission) })
        stuck2.removeAll(account: acct)
        #expect(!files(dir, acct).isEmpty)
        let box = Box(); box.account = acct
        let offline = host(ScreenCache(baseURL: dir), box)
        offline.start()
        #expect(offline.renderable == nil)
    }

    @Test func anUnreadableFileSurvivesEviction() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("host-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        final class Unreadable { var name: String? }
        let hidden = Unreadable()
        let cache = ScreenCache(baseURL: dir, readFile: { url in
            if url.lastPathComponent == hidden.name { throw CocoaError(.fileReadNoPermission) }
            return try Data(contentsOf: url)
        })
        let data = try ScreenFixture.data("sleep_full")
        cache.store(data: data, account: acct, screen: "sleep", params: ["n": "0"], savedAt: t0)
        hidden.name = files(dir, acct).first?.lastPathComponent
        for i in 1..<22 { cache.store(data: data, account: acct, screen: "sleep", params: ["n": String(i)], savedAt: t0 + Double(i)) }
        // The oldest file could not be read: it stays, and is not counted. The readable ones are trimmed to 20.
        #expect(files(dir, acct).contains { $0.lastPathComponent == hidden.name })
        #expect(files(dir, acct).count == ScreenCache.maxSnapshotsPerAccount + 1)
        #expect(cache.load(account: acct, screen: "sleep", params: ["n": "1"]) == nil)
        #expect(cache.load(account: acct, screen: "sleep", params: ["n": "21"]) != nil)
        // A file that was read and is corrupt is removed by eviction.
        let corrupt = files(dir, acct).first { $0.lastPathComponent != hidden.name }!
        try Data("{broken".utf8).write(to: corrupt)
        cache.store(data: data, account: acct, screen: "sleep", params: ["n": "22"], savedAt: t0 + 22)
        #expect(!FileManager.default.fileExists(atPath: corrupt.path))
    }

    // MARK: Review round 2

    @Test func aCancelledRequestAfterAnAccountSwitchLeavesNothingOfTheOldAccount() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = Box(); box.account = acct
        box.next = { p in try self.payload(try self.v2Data(days: nil), account: self.acct, params: p) }
        let h = host(cache, box)
        await h.refresh()
        #expect(h.renderable != nil)
        box.next = { _ in
            box.inFlight = true
            await withCheckedContinuation { box.continuation = $0 }
            throw URLError(.cancelled)
        }
        box.inFlight = false
        let running = Task { await h.refresh() }
        await waitInFlight(box)
        box.account = other
        running.cancel()
        box.continuation?.resume()
        await running.value
        #expect(h.renderable == nil && h.machine.account == other)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(acct).path))
    }

    @Test func aFailedNewerOutcomeNeverBlocksAnOlderSuccess() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = Box(); first.account = acct
        let second = Box(); second.account = acct
        let older = try payload(try v2Data(days: nil, refresh: 60), account: acct)
        first.next = { _ in
            first.inFlight = true
            await withCheckedContinuation { first.continuation = $0 }
            return older
        }
        second.next = { _ in try self.payload(try ScreenFixture.data("client_all_unrenderable"), account: self.acct) }
        let x = host(cache, first), y = host(cache, second)
        let running = Task { await x.refresh() }
        await waitInFlight(first)
        await y.refresh() // newer request, nothing renderable
        #expect(y.state == .error)
        first.continuation?.resume()
        await running.value
        #expect(x.content?.refreshAfterSeconds == 60 && x.cachedSavedAt == nil)
        #expect(cache.load(account: acct, screen: "sleep")?.response.refreshAfterSeconds == 60)
    }

    @Test func orderingFollowsTheEffectiveStorageIdentity() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = Box(); first.account = acct
        let second = Box(); second.account = acct
        // The older request asked for days=7; the server normalized it to 30.
        let older = try payload(try v2Data(days: "30", refresh: 60), account: acct, params: ["days": "7"])
        let newer = try payload(try v2Data(days: "30", refresh: 90), account: acct, params: ["days": "30"])
        first.next = { _ in
            first.inFlight = true
            await withCheckedContinuation { first.continuation = $0 }
            return older
        }
        second.next = { _ in newer }
        let x = host(cache, first, params: ["days": "7"]), y = host(cache, second, params: ["days": "30"])
        let running = Task { await x.refresh() }
        await waitInFlight(first)
        await y.refresh()
        first.continuation?.resume()
        await running.value
        #expect(cache.load(account: acct, screen: "sleep", params: ["days": "30"])?.response.refreshAfterSeconds == 90)
        #expect(y.content?.refreshAfterSeconds == 90 && x.content?.refreshAfterSeconds == 90)
        #expect(files(dir, acct).count == 1)
    }

    @Test func aCorruptLedgerFailsClosedAndRecovers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("host-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = try ScreenFixture.data("sleep_full")
        let before = ScreenCache(baseURL: dir)
        before.store(data: data, account: acct, screen: "sleep", savedAt: t0)
        before.store(data: data, account: other, screen: "sleep", savedAt: t0)
        #expect(ScreenCache(baseURL: dir).load(account: acct, screen: "sleep") != nil) // a missing ledger is fine
        try Data("{broken".utf8).write(to: dir.appendingPathComponent("invalidations.json"))
        let rebuilt = ScreenCache(baseURL: dir)
        #expect(!rebuilt.isBlocked)
        #expect(rebuilt.load(account: acct, screen: "sleep") == nil && rebuilt.load(account: other, screen: "sleep") == nil)
        #expect(rebuilt.store(data: data, account: acct, screen: "sleep", savedAt: t0 + 5))
        #expect(rebuilt.load(account: acct, screen: "sleep")?.savedAt == t0 + 5)
        // The rebuilt ledger was persisted: the next process sees the same state.
        let next = ScreenCache(baseURL: dir)
        #expect(next.load(account: acct, screen: "sleep")?.savedAt == t0 + 5 && next.load(account: other, screen: "sleep") == nil)
    }

    @Test func anUnwritableLedgerBlocksTheCacheUntilItCanBeWritten() throws {
        final class Gate { var writable = false }
        let gate = Gate()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("host-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = try ScreenFixture.data("sleep_full")
        ScreenCache(baseURL: dir).store(data: data, account: acct, screen: "sleep", savedAt: t0)
        try Data("{broken".utf8).write(to: dir.appendingPathComponent("invalidations.json"))
        let cache = ScreenCache(baseURL: dir, writeFile: { data, url in
            guard gate.writable else { throw CocoaError(.fileWriteNoPermission) }
            try data.write(to: url, options: .atomic)
        })
        #expect(cache.isBlocked)
        #expect(cache.load(account: acct, screen: "sleep") == nil)
        #expect(files(dir, acct).count == 1)
        gate.writable = false
        #expect(!cache.store(data: data, account: other, screen: "sleep", savedAt: t0)) // skipped while blocked
        #expect(files(dir, other).isEmpty)
        gate.writable = true
        #expect(cache.store(data: data, account: acct, screen: "sleep", savedAt: t0 + 9)) // the next operation retries the write
        #expect(!cache.isBlocked)
        #expect(cache.load(account: acct, screen: "sleep")?.savedAt == t0 + 9)

        // A purge whose ledger write fails reports it and blocks; recovery keeps the purge.
        gate.writable = false
        #expect(!cache.remove(account: acct, screen: "sleep"))
        #expect(cache.isBlocked && cache.load(account: acct, screen: "sleep") == nil)
        gate.writable = true
        #expect(cache.store(data: data, account: acct, screen: "sleep", savedAt: t0 + 20))
        #expect(ScreenCache(baseURL: dir).load(account: acct, screen: "sleep")?.savedAt == t0 + 20)
    }
}
