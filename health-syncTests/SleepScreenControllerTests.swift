import Foundation
import Testing
@testable import health_sync

@MainActor
struct SleepScreenControllerTests {
    private let acct = ScreenCache.accountKey(forFingerprint: "a")
    private let other = ScreenCache.accountKey(forFingerprint: "b")
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeCache() -> (ScreenCache, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sleep-ctl-\(UUID().uuidString)", isDirectory: true)
        return (ScreenCache(baseURL: dir), dir)
    }

    private func payload(_ name: String, account: String) throws -> ScreenPayload {
        let data = try ScreenFixture.data(name)
        return ScreenPayload(response: try JSONDecoder().decode(ScreenResponse.self, from: data), data: data, account: account)
    }

    private final class Box {
        var next: @MainActor () async throws -> ScreenPayload = { throw URLError(.notConnectedToInternet) }
        var account: String?
        var fetches = 0
    }

    private let defaults: UserDefaults = {
        let d = UserDefaults(suiteName: "sleep-ctl-\(UUID().uuidString)")!
        return d
    }()

    private func make(_ cache: ScreenCache, _ box: Box) -> SleepScreenController {
        SleepScreenController(cache: cache,
                              fetch: { box.fetches += 1; return try await box.next() },
                              accountKey: { box.account },
                              now: { Date(timeIntervalSince1970: 1_800_000_000) },
                              defaults: defaults)
    }

    private func snapshotExists(_ dir: URL, _ account: String) -> Bool {
        let all = (try? FileManager.default.contentsOfDirectory(at: dir.appendingPathComponent(account), includingPropertiesForKeys: nil)) ?? []
        return all.contains { $0.lastPathComponent.hasPrefix("sleep.") && $0.pathExtension == "json" }
    }

    @Test func disabledGivesLegacyAndRemovesSnapshot() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        cache.store(data: try ScreenFixture.data("sleep_full"), account: acct, screen: "sleep", savedAt: t0)
        let box = Box(); box.account = acct
        let p = try payload("sleep_disabled", account: acct)
        box.next = { p }
        let c = make(cache, box)
        c.start()
        #expect(c.renderable != nil)
        await c.refresh()
        #expect(c.renderable == nil)
        #expect(c.state == .legacy)
        #expect(!snapshotExists(dir, acct))
    }

    @Test func successThenNetworkErrorKeepsCachedSnapshot() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = Box(); box.account = acct
        let p = try payload("sleep_full", account: acct)
        box.next = { p }
        let c = make(cache, box)
        c.start()
        #expect(c.renderable == nil)
        await c.refresh()
        let fresh = try #require(c.renderable)
        #expect(fresh.savedAt == nil)
        #expect(snapshotExists(dir, acct))
        box.next = { throw URLError(.notConnectedToInternet) }
        await c.refresh()
        let cached = try #require(c.renderable)
        #expect(cached.savedAt == t0)
    }

    @Test func notFoundGivesLegacy() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = Box(); box.account = acct
        box.next = { throw ServerError.http(404, nil) }
        let c = make(cache, box)
        c.start()
        await c.refresh()
        #expect(c.renderable == nil)
        #expect(c.state == .legacy)
    }

    @Test func forbiddenRemovesAccountDirectory() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        cache.store(data: try ScreenFixture.data("sleep_full"), account: acct, screen: "sleep", savedAt: t0)
        let box = Box(); box.account = acct
        box.next = { throw ServerError.http(403, nil) }
        let c = make(cache, box)
        c.start()
        await c.refresh()
        #expect(c.renderable == nil)
        #expect(c.state == .accessDenied)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(acct).path))
    }

    @Test func offlineColdStartShowsStoredSnapshotBeforeAnyFetch() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        cache.store(data: try ScreenFixture.data("sleep_full"), account: acct, screen: "sleep", savedAt: t0)
        let box = Box(); box.account = acct
        let c = make(cache, box)
        c.start()
        #expect(box.fetches == 0)
        #expect(try #require(c.renderable).savedAt == t0)
        await c.refresh()
        #expect(box.fetches == 1)
        #expect(try #require(c.renderable).savedAt == t0)
    }

    @Test func configurationChangedHandlesAccountChange() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        cache.store(data: try ScreenFixture.data("sleep_full"), account: acct, screen: "sleep", savedAt: t0)
        let box = Box(); box.account = acct
        let c = make(cache, box)
        c.start()
        #expect(c.renderable != nil)
        box.next = { box.account = self.other; throw ServerError.configurationChanged }
        await c.refresh()
        #expect(c.machine.account == other)
        #expect(c.renderable == nil)
        #expect(!snapshotExists(dir, acct))
    }

    @Test func signedOutNeverFetches() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = Box(); box.account = nil
        let c = make(cache, box)
        c.start()
        await c.refresh()
        #expect(box.fetches == 0)
        #expect(c.renderable == nil)
    }

    @Test func recreatedControllerPurgesPreviousAccountSnapshot() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        cache.store(data: try ScreenFixture.data("sleep_full"), account: acct, screen: "sleep", savedAt: t0)
        let box = Box(); box.account = acct
        make(cache, box).start()
        #expect(snapshotExists(dir, acct))
        box.account = other
        let c = make(cache, box)
        c.start()
        #expect(!snapshotExists(dir, acct))
        #expect(c.renderable == nil)
    }

    // MARK: Built-in loaders (plan P6)

    private final class Counter { var count = 0 }

    @Test func builtInLoadSkippedWhileServerScreenShows() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        cache.store(data: try ScreenFixture.data("sleep_full"), account: acct, screen: "sleep", savedAt: t0)
        let box = Box(); box.account = acct
        let p = try payload("sleep_full", account: acct)
        box.next = { p }
        let c = make(cache, box)
        let builtIn = Counter()
        c.start()
        await c.refresh(builtIn: { builtIn.count += 1 })   // appearing
        await c.refresh(builtIn: { builtIn.count += 1 })   // pull to refresh
        #expect(c.isShowingServerScreen)
        #expect(builtIn.count == 0)
        #expect(box.fetches == 2)
    }

    @Test func builtInLoadRunsWithoutServerScreen() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = Box(); box.account = acct
        box.next = { throw ServerError.http(404, nil) }
        let c = make(cache, box)
        let builtIn = Counter()
        c.start()
        await c.refresh(builtIn: { builtIn.count += 1 })   // appearing
        await c.refresh(builtIn: { builtIn.count += 1 })   // pull to refresh
        #expect(!c.isShowingServerScreen)
        #expect(builtIn.count == 2)
    }

    @Test func builtInLoadRunsWhenServerScreenGoesAway() async throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        cache.store(data: try ScreenFixture.data("sleep_full"), account: acct, screen: "sleep", savedAt: t0)
        let box = Box(); box.account = acct
        let disabled = try payload("sleep_disabled", account: acct)
        box.next = { disabled }
        let c = make(cache, box)
        let builtIn = Counter()
        c.start()
        #expect(c.isShowingServerScreen)
        await c.refresh(builtIn: { builtIn.count += 1 })
        #expect(!c.isShowingServerScreen)
        #expect(builtIn.count == 1)
    }

    @Test func builtInLoadNeededOnlyWhenServerScreenStopsAndNothingShown() {
        #expect(SleepScreenController.needsBuiltInLoad(showingServerScreen: false, hasData: false, isLoading: false))
        #expect(!SleepScreenController.needsBuiltInLoad(showingServerScreen: true, hasData: false, isLoading: false))
        #expect(!SleepScreenController.needsBuiltInLoad(showingServerScreen: false, hasData: true, isLoading: false))
        #expect(!SleepScreenController.needsBuiltInLoad(showingServerScreen: false, hasData: false, isLoading: true))
    }

    @Test func unchangedAccountIsNotRewritten() throws {
        let (cache, dir) = makeCache()
        defer { try? FileManager.default.removeItem(at: dir) }
        let box = Box(); box.account = acct
        let c = make(cache, box)
        c.start()
        #expect(defaults.string(forKey: SleepScreenController.lastAccountDefaultsKey) == acct)
        var writes = 0
        let observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: nil) { _ in writes += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        c.start()
        c.start()
        #expect(writes == 0)
    }
}
