import Foundation
import Testing
@testable import health_sync

private final class ScreenFixtureBundleToken {}

nonisolated enum ScreenFixture {
    static func data(_ name: String) throws -> Data {
        let bundle = Bundle(for: ScreenFixtureBundleToken.self)
        let url = try #require(
            bundle.url(forResource: name, withExtension: "json")
                ?? bundle.url(forResource: name, withExtension: "json", subdirectory: "ScreenFixtures"),
            "fixture \(name).json is not in the test bundle")
        return try Data(contentsOf: url)
    }

    static func response(_ name: String) throws -> ScreenResponse {
        try JSONDecoder().decode(ScreenResponse.self, from: data(name))
    }
}

nonisolated struct ScreenModelsTests {
    private let fullIDs = ["sleep.cards", "sleep.insight", "sleep.structure", "sleep.stages_chart", "sleep.source"]

    @Test func everySleepFixtureDecodes() throws {
        for name in ["sleep_full", "sleep_latest_older", "sleep_no_reference", "sleep_preliminary", "sleep_stages_not_measured"] {
            let r = try ScreenFixture.response(name)
            #expect(r.key == "sleep" && r.enabled, "\(name)")
            #expect(r.hasRenderableHero, "\(name)")
            #expect(r.blocks.map(\.id) == fullIDs, "\(name)")
            #expect(r.renderableBlocks.count == 5 && r.wireBlockCount == 5, "\(name)")
            guard case .success = ScreenOutcome.classify(r, expectedKey: "sleep") else {
                Issue.record("\(name) is not a success"); continue
            }
        }
    }

    @Test func fullFixtureIsTyped() throws {
        let r = try ScreenFixture.response("sleep_full")
        guard case .ring(let ring) = try #require(r.hero) else { Issue.record("hero is not a ring"); return }
        #expect(ring.common.action?.key == "sleep_duration")
        #expect(ring.fraction != nil)
        guard case .chartStacked(let chart) = r.blocks[3] else { Issue.record("not a chart"); return }
        #expect(chart.unit != .unknown && chart.series.count >= 4 && !chart.points.isEmpty)
        guard case .insightSlot(let slot) = r.blocks[1] else { Issue.record("not a slot"); return }
        #expect(slot.slot == "sleep")
    }

    @Test func preliminaryFixtureKeepsStateAndLabel() throws {
        let r = try ScreenFixture.response("sleep_preliminary")
        #expect(r.labels?.preliminary?.isEmpty == false)
        guard case .valueCards(let cards) = r.blocks[0], case .breakdown(let breakdown) = r.blocks[2] else {
            Issue.record("unexpected blocks"); return
        }
        #expect(cards.common.state == .preliminary && breakdown.common.state == .preliminary)
    }

    @Test func stagesNotMeasuredKeepsTheNote() throws {
        let r = try ScreenFixture.response("sleep_stages_not_measured")
        guard case .breakdown(let b) = r.blocks[2] else { Issue.record("not a breakdown"); return }
        // A ring reports only time without a phase: no deep/core/rem segment, the note stays.
        #expect(b.note?.isEmpty == false)
        #expect(b.segments.allSatisfy { $0.kind == .unspecified || $0.kind == .awake })
    }

    @Test func emptyAndDisabled() throws {
        let empty = try ScreenFixture.response("sleep_empty")
        #expect(empty.enabled && empty.wireBlockCount == 0 && !empty.hasRenderableHero)
        #expect(ScreenOutcome.classify(empty, expectedKey: "sleep") == .empty(empty))
        let disabled = try ScreenFixture.response("sleep_disabled")
        #expect(!disabled.enabled)
    }

    @Test func unknownPartsAreNormalizedAndSkipped() throws {
        let r = try ScreenFixture.response("client_unknown_parts")
        #expect(r.wireBlockCount == 6)
        #expect(r.blocks.map(\.id) == ["sleep.cards", "sleep.trend", "sleep.insight", "sleep.structure", "sleep.stages_chart", "sleep.source"])
        #expect(r.renderableBlocks.map(\.id) == ["sleep.cards", "sleep.insight", "sleep.structure", "sleep.stages_chart", "sleep.source"])
        #expect(r.blocks[1] == .unsupported(id: "sleep.trend", type: "chart_series"))
        // Hero: unknown action kind dropped, unknown field ignored.
        guard case .ring(let hero) = try #require(r.hero) else { Issue.record("hero is not a ring"); return }
        #expect(hero.common.action == nil)
        // Unknown icon -> nil, known icon kept.
        guard case .valueCards(let cards) = r.blocks[0] else { Issue.record("not cards"); return }
        #expect(cards.items.count == 2 && cards.items[0].icon == nil && cards.items[1].icon == .wake)
        // Unknown state -> ready.
        guard case .breakdown(let breakdown) = r.blocks[3] else { Issue.record("not a breakdown"); return }
        #expect(breakdown.common.state == .ready)
        // Unknown unit handled; unknown stage kept raw and typed .other.
        guard case .chartStacked(let chart) = r.blocks[4] else { Issue.record("not a chart"); return }
        #expect(chart.unit == .unknown)
        let extra = try #require(chart.series.last)
        #expect(extra.stage == "light_future" && extra.kind == .other && extra.label == "Лёгкий")
        #expect(chart.series.map(\.kind).prefix(5) == [.deep, .core, .rem, .unspecified, .awake])
    }

    @Test func malformedBlocksBecomeUnsupportedAndValidOnesKeepOrder() throws {
        let r = try ScreenFixture.response("client_malformed_blocks")
        #expect(r.wireBlockCount == 7)
        #expect(r.blocks[0] == .unsupported(id: "sleep.cards", type: "value_cards"))
        #expect(r.blocks[2] == .unsupported(id: "sleep.bad_ring", type: "ring"))
        #expect(r.blocks[6] == .unsupported(id: "sleep.wrong_payload", type: "list"))
        #expect(r.renderableBlocks.map(\.id) == ["sleep.insight", "sleep.structure", "sleep.stages_chart", "sleep.source"])
        guard case .success = ScreenOutcome.classify(r, expectedKey: "sleep") else { Issue.record("expected success"); return }
    }

    @Test func allUnrenderableIsFailed() throws {
        let r = try ScreenFixture.response("client_all_unrenderable")
        #expect(r.wireBlockCount == 2 && r.renderableBlocks.isEmpty && !r.hasRenderableHero)
        #expect(ScreenOutcome.classify(r, expectedKey: "sleep") == .failed)
    }

    @Test func keyMismatchIsFailed() throws {
        let r = try ScreenFixture.response("sleep_full")
        #expect(ScreenOutcome.classify(r, expectedKey: "recovery") == .failed)
    }

    @Test func missingBlocksFailsDecoding() {
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(ScreenResponse.self, from: Data(#"{"key":"sleep","enabled":true}"#.utf8))
        }
    }

    @Test func missingOrNonBoolEnabledFailsDecoding() {
        for json in [#"{"key":"sleep","blocks":[]}"#, #"{"key":"sleep","enabled":"yes","blocks":[]}"#, #"{"key":"sleep","enabled":null,"blocks":[]}"#] {
            #expect(throws: (any Error).self) {
                try JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8))
            }
        }
    }

    @Test func nonObjectElementDoesNotFailTheArray() throws {
        let json = #"{"key":"sleep","enabled":true,"blocks":[42,null,{"id":"x","type":"insight_slot","insight_slot":{"slot":"energy"}}]}"#
        let r = try JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8))
        #expect(r.wireBlockCount == 3 && r.renderableBlocks.map(\.id) == ["x"])
    }

    @Test func valueCardsDropInvalidItemsAndKeepValid() throws {
        let json = #"""
        {"key":"sleep","enabled":true,"blocks":[{"id":"c","type":"value_cards","value_cards":{"items":[
        {"title":"","value_text":"1"},{"title":"A","value_text":"2","icon":"moon"},{"title":"B"}]}}]}
        """#
        let r = try JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8))
        guard case .valueCards(let c) = r.blocks[0] else { Issue.record("not cards"); return }
        #expect(c.items.map(\.title) == ["A"] && c.items[0].icon == .moon)
    }

    @Test func chartNeedsUnitSeriesAndPointsArray() throws {
        func decode(_ chart: String) throws -> ScreenBlock {
            let json = #"{"key":"sleep","enabled":true,"blocks":[{"id":"c","type":"chart_stacked","chart_stacked":\#(chart)}]}"#
            return try JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8)).blocks[0]
        }
        #expect(try !decode(#"{"unit":"hours","series":[{"stage":"deep","label":"D"}]}"#).isRenderable)
        #expect(try !decode(#"{"series":[{"stage":"deep","label":"D"}],"points":[]}"#).isRenderable)
        #expect(try !decode(#"{"unit":"hours","series":[],"points":[]}"#).isRenderable)
        #expect(try decode(#"{"unit":"minutes","series":[{"stage":"deep","label":"D"}],"points":[]}"#).isRenderable)
    }

    @Test func actionNeedsKindKeyDateAndLabel() throws {
        func hero(_ action: String) throws -> ScreenBlockCommon? {
            let json = #"{"key":"sleep","enabled":true,"blocks":[],"hero":{"id":"h","type":"ring","action":\#(action),"ring":{"value_text":"1","caption":"c"}}}"#
            guard case .ring(let r) = try JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8)).hero else { return nil }
            return r.common
        }
        #expect(try hero(#"{"kind":"open_explanation","key":"k","date":"2026-12-11","label":"L"}"#)?.action != nil)
        #expect(try hero(#"{"kind":"open_explanation","key":"","date":"2026-12-11","label":"L"}"#)?.action == nil)
        #expect(try hero(#"{"kind":"open_explanation","key":"k","date":"2026-12-11"}"#)?.action == nil)
        #expect(try hero(#"{"kind":"open_url","key":"k","date":"2026-12-11","label":"L"}"#)?.action == nil)
    }
}
