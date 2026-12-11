import Foundation
import Testing
@testable import health_sync

@MainActor
struct ScreenWiringTests {
    @MainActor
    private final class Fixture {
        enum Reply { case content, empty, disabled, offline }

        var reply = Reply.content
        var requests: [[String: String]] = []
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        lazy var defaults = UserDefaults(suiteName: suite)!

        func host(key: String, params: [String: String]) -> ServerScreenHost {
            let account = ScreenCache.accountKey(forFingerprint: "screen-wiring")
            return ServerScreenHost(key: key, params: params, cache: ScreenCache(baseURL: directory), fetch: { params in
                self.requests.append(params)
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
            let decision = gate.updated(showing: model.isShowingServerScreen, state: model.host.state)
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
