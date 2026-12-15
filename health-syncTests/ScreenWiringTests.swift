import Foundation
import Testing
@testable import health_sync

@MainActor
struct ScreenWiringTests {
    @Test func bundledRefreshLoadsUpdatedCaptureBeforeNativeFallback() async {
        let model = TodayScreenLayout.makeModel()
        var events: [String] = []
        await TodayScreenLayout.verdict.refresh(model, bundled: true, gate: { .initial },
                                                insights: { events.append("capture") },
                                                native: { events.append("native") })
        #expect(events == ["capture", "native"])
        events.removeAll()
        await TodayScreenLayout.verdict.refresh(model, bundled: true, gate: { .server },
                                                insights: { events.append("capture") },
                                                native: { events.append("native") })
        #expect(events == ["capture"])
    }

    @MainActor
    final class Fixture {
        enum Reply { case content, empty, disabled, offline }

        var reply = Reply.content
        var beforeReply: (@MainActor () async -> Void)?
        var requests: [[String: String]] = []
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        lazy var defaults = UserDefaults(suiteName: suite)!

        func host(key: String, params: [String: String]) -> ServerScreenHost {
            let account = ScreenCache.accountKey(forFingerprint: "screen-wiring")
            return ServerScreenHost(key: key, params: params, cache: ScreenCache(baseURL: directory), fetch: { params in
                self.requests.append(params)
                await self.beforeReply?()
                if self.reply == .offline { throw URLError(.notConnectedToInternet) }
                let block = #"{"id":"s","type":"stat","stat":{"value_text":"1","label":"L"}}"#
                let data = Data(#"{"key":"\#(key)","enabled":\#(self.reply != .disabled),"blocks":[\#(self.reply == .content ? block : "")]}"#.utf8)
                return ScreenPayload(response: try JSONDecoder().decode(ScreenResponse.self, from: data),
                                     data: data, account: account, requestParams: params)
            }, accountKey: { account }, defaults: defaults)
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @Test func initialRequestIdentities() async {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let cases: [(DashboardScreenRequest, Int, String, [String: String])] = [
            (.energy, EnergyDataController.historyDays, "energy", ["days": "14"]),
            (.section("recovery"), DashboardScreenRequest.sectionDays, "section", ["section": "recovery", "days": "30"]),
            (.trends, DashboardScreenRequest.trendsDays, "trends", ["days": "30"]),
            (.section("cardio"), 90, "section", ["section": "cardio", "days": "90"]),
            (.trends, 14, "trends", ["days": "30"]),
            (.energy, 90, "energy", ["days": "14"])
        ]
        for (screen, days, key, expected) in cases {
            let model = screen.model(days: days, makeHost: fixture.host)
            await model.run()
            #expect(model.host.key == key)
            #expect(fixture.requests.last == expected)
        }
    }

    @MainActor
    private struct NativeLoader {
        var gate = LegacyLoadGate.waiting
        var calls = 0

        // SwiftUI restarts the native task only when its gate identity changes.
        mutating func observe(_ model: ServerScreenContainerModel, hasData: Bool = false) {
            let decision = model.nativeGate(previous: gate)
            if decision != gate, decision.shouldLoad(hasData: hasData) { calls += 1 }
            gate = decision
        }

        mutating func refresh(_ model: ServerScreenContainerModel) async {
            let previous = gate
            await model.refresh()
            observe(model)
            if gate.shouldRefresh(from: previous) { calls += 1 }
        }
    }

    @Test func onlyUndecidedColdLoadShowsWaitingUI() {
        #expect(LegacyLoadGate.waiting.updated(showing: false, state: .loading, waitExpired: false) == .waiting)
        #expect(LegacyLoadGate.waiting.updated(showing: false, state: .loading, waitExpired: true) == .initial)
        #expect(LegacyLoadGate.initial.updated(showing: false, state: .loading, waitExpired: false) == .initial)
        #expect(LegacyLoadGate.server.updated(showing: false, state: .loading, waitExpired: false) == .restored)
    }

    @Test func lateScreenTakesOverAfterSingleNativeLoad() async {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let model = DashboardScreenRequest.section("recovery").model(days: 30, makeHost: fixture.host)
        var native = NativeLoader()
        fixture.beforeReply = {
            native.observe(model)
            #expect(native.gate == .waiting)
            await model.waitForNativeFallback { duration in
                #expect(duration == .seconds(3))
            }
            native.observe(model)
            native.observe(model)
            #expect(native.gate == .initial)
            #expect(native.calls == 1)
        }
        await model.run()
        fixture.beforeReply = nil
        native.observe(model)
        #expect(native.gate == .server)
        await native.refresh(model)
        #expect(native.calls == 1)
    }

    @Test func failedRangeSwitchKeepsRetryForPreviousContent() async {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let model = DashboardScreenRequest.section("recovery").model(days: 30, makeHost: fixture.host)
        await model.run()
        let date = model.host.snapshotDate
        #expect(date != nil)
        model.selectRange(ScreenRange(param: "days", options: [7, 30], selected: 30), value: 7)
        #expect(model.bannerDate == nil)
        fixture.reply = .offline
        await model.run()
        #expect(model.bannerDate == date)
        fixture.reply = .content
        await model.refresh()
        #expect(model.bannerDate == nil)
    }

    @Test func snapshotShowsWhileNewHostRefreshes() async {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let request = DashboardScreenRequest.energy
        await request.model(days: 14, makeHost: fixture.host).run()
        let model = request.model(days: 14, makeHost: fixture.host)
        var native = NativeLoader()
        fixture.beforeReply = {
            native.observe(model)
            #expect(model.renderable?.savedAt != nil)
            #expect(model.host.cachedSavedAt == nil)
            #expect(native.gate == .server)
        }
        await model.run()
        fixture.beforeReply = nil
        native.observe(model)
        #expect(fixture.requests.count == 2)
        #expect(model.renderable != nil)
        #expect(model.renderable?.savedAt == nil)
        #expect(native.calls == 0)
    }

    @Test(arguments: [false, true])
    func coldFallbackLoadsOnce(offline: Bool) async {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        fixture.reply = offline ? .offline : .disabled
        let model = DashboardScreenRequest.energy.model(days: 14, makeHost: fixture.host)
        var native = NativeLoader()
        native.observe(model)
        #expect(native.calls == 0)
        await model.run()
        native.observe(model)
        native.observe(model)
        #expect(!model.isShowingServerScreen)
        #expect(native.calls == 1)
        await native.refresh(model)
        #expect(native.calls == 2)
    }

    @Test(arguments: [false, true])
    func serverOwnsLoadsUntilDisabled(empty: Bool) async {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        fixture.reply = empty ? .empty : .content
        let model = DashboardScreenRequest.trends.model(days: 30, makeHost: fixture.host)
        var native = NativeLoader()
        native.observe(model)
        await model.run()
        native.observe(model)
        await native.refresh(model)
        #expect(model.isShowingServerScreen)
        #expect(model.renderable?.0.renderableBlocks.isEmpty == empty)
        #expect(native.calls == 0)

        fixture.reply = .offline
        await native.refresh(model)
        #expect(model.renderable?.savedAt != nil)
        #expect(native.calls == 0)

        fixture.reply = .disabled
        await native.refresh(model)
        native.observe(model)
        #expect(!model.isShowingServerScreen)
        #expect(native.calls == 1)
        #expect(!native.gate.shouldLoad(hasData: true))
    }
}
