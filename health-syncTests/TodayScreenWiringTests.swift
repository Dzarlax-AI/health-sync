import Testing
@testable import health_sync

@MainActor
struct TodayScreenWiringTests {
    // Match Today's appearance task identity and refresh ownership.
    @MainActor
    private final class NativeLoads {
        var gate = LegacyLoadGate.waiting
        var calls = 0
        var insightRefreshes = 0

        func observe(_ layout: TodayScreenLayout, _ model: ServerScreenContainerModel) {
            let next = layout.nativeGate(previous: gate, model: model)
            if next.isNative && !gate.isNative { calls += 1 }
            gate = next
        }

        func refresh(_ layout: TodayScreenLayout, _ model: ServerScreenContainerModel) async {
            await layout.refresh(model, gate: { layout.nativeGate(previous: self.gate, model: model) },
                                 insights: { self.insightRefreshes += 1 }) {
                self.calls += 1
            }
            observe(layout, model)
        }
    }

    @Test(arguments: [false, true])
    func coldFallbackLoadsNativeOnce(offline: Bool) async {
        let fixture = ScreenWiringTests.Fixture()
        defer { fixture.cleanUp() }
        fixture.reply = offline ? .offline : .disabled
        let model = TodayScreenLayout.makeModel(makeHost: fixture.host)
        let layout = TodayScreenLayout(usesVerdict: true, unavailable: false)
        let native = NativeLoads()
        native.observe(layout, model)
        #expect(native.calls == 0)
        await layout.serverModel(model)?.run()
        native.observe(layout, model)
        native.observe(layout, model)
        #expect(model.host.key == "today")
        #expect(fixture.requests == [[:]])
        #expect(model.renderable == nil)
        #expect(native.calls == 1)
    }

    @Test(arguments: [false, true])
    func serverOwnsAppearanceAndRefreshUntilDisabled(empty: Bool) async {
        let fixture = ScreenWiringTests.Fixture()
        defer { fixture.cleanUp() }
        fixture.reply = empty ? .empty : .content
        let layout = TodayScreenLayout(usesVerdict: true, unavailable: false)
        let model = TodayScreenLayout.makeModel(makeHost: fixture.host)
        let native = NativeLoads()
        await layout.serverModel(model)?.run()
        native.observe(layout, model)
        #expect(native.gate == .server)
        await native.refresh(layout, model)
        #expect(native.insightRefreshes == 1)
        #expect(model.renderable?.0.renderableBlocks.isEmpty == empty)
        fixture.reply = .offline
        await native.refresh(layout, model)
        #expect(model.renderable?.savedAt != nil)
        #expect(native.calls == 0)
        fixture.reply = .disabled
        await native.refresh(layout, model)
        native.observe(layout, model)
        #expect(model.renderable == nil)
        #expect(native.calls == 1)
        await native.refresh(layout, model)
        #expect(native.calls == 2)
        #expect(native.insightRefreshes == 4)
    }

    @Test func cachedTodayWarnsOnlyAfterFailedRefresh() async {
        let fixture = ScreenWiringTests.Fixture()
        defer { fixture.cleanUp() }
        await TodayScreenLayout.makeModel(makeHost: fixture.host).run()
        let model = TodayScreenLayout.makeModel(makeHost: fixture.host)
        fixture.beforeReply = {
            #expect(model.renderable?.savedAt != nil)
            #expect(model.host.cachedSavedAt == nil)
        }
        fixture.reply = .offline
        await model.run()
        #expect(model.host.cachedSavedAt != nil)
        fixture.reply = .content
        await model.refresh()
        fixture.beforeReply = nil
        #expect(model.renderable != nil)
        #expect(model.renderable?.savedAt == nil)
        #expect(model.host.cachedSavedAt == nil)
    }

    @Test func verdictTimeoutRespectsLayoutAndRefreshOwnership() async {
        let fixture = ScreenWiringTests.Fixture()
        defer { fixture.cleanUp() }
        let model = TodayScreenLayout.makeModel(makeHost: fixture.host)
        let native = NativeLoads()
        fixture.beforeReply = {
            native.observe(.verdict, model)
            #expect(native.gate == .waiting)
            await model.waitForNativeFallback { _ in }
            #expect(TodayScreenLayout.pending.nativeGate(previous: .waiting, model: model) == .waiting)
            native.observe(.verdict, model)
            native.observe(.verdict, model)
            #expect(native.gate == .initial)
            #expect(native.calls == 1)
        }
        await model.run()
        fixture.beforeReply = nil
        native.observe(.verdict, model)
        #expect(native.gate == .server)
        await native.refresh(.verdict, model)
        #expect(native.calls == 1)
        #expect(native.insightRefreshes == 1)
    }

    @Test func headerDateFollowsRenderedContent() {
        let screen = "2026-12-09"
        let briefing = "2026-12-10"
        let insights = "2026-12-11"
        #expect(TodayScreenLayout.headerDate(showingServer: true, screen: screen, briefing: briefing, insights: insights) == screen)
        #expect(TodayScreenLayout.headerDate(showingServer: true, screen: nil, briefing: briefing, insights: insights) == nil)
        #expect(TodayScreenLayout.headerDate(showingServer: false, screen: screen, briefing: briefing, insights: insights) == briefing)
        #expect(TodayScreenLayout.headerDate(showingServer: false, screen: screen, briefing: nil, insights: insights) == insights)
    }

    @Test func onlyVerdictRequestsToday() async {
        let fixture = ScreenWiringTests.Fixture()
        defer { fixture.cleanUp() }
        let model = TodayScreenLayout.makeModel(makeHost: fixture.host)
        for (verdict, unavailable) in [(Bool?.none, false), (false, false), (nil, true)] {
            let layout = TodayScreenLayout(usesVerdict: verdict, unavailable: unavailable)
            #expect(layout.serverModel(model) == nil)
            await layout.serverModel(model)?.run()
            await layout.serverModel(model)?.refresh()
            #expect(layout.nativeGate(previous: .waiting, model: model).isNative == (verdict != nil || unavailable))
        }
        #expect(fixture.requests.isEmpty)
    }

    @Test func serverTabKeysSelectRootTabs() {
        var selection = TabSelection.settings
        let select = SelectTabAction { selection = $0 }
        for (key, expected) in [("today", TabSelection.today), ("sleep", .sleep), ("trends", .trends)] {
            if let tab = ScreenNavigationMapper.tab(for: key) { select(tab) }
            #expect(selection == expected)
        }
        #expect(ScreenNavigationMapper.tab(for: "settings") == nil)
        #expect(ScreenNavigationMapper.tab(for: "energy") == nil)
    }
}
