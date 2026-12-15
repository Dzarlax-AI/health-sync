import Foundation
import SwiftUI
import Testing
@testable import health_sync

nonisolated struct ScreenBlockViewsTests {
    private let names = ["sleep_full", "sleep_preliminary", "sleep_no_reference", "sleep_latest_older",
                         "sleep_stages_not_measured", "sleep_empty", "client_unknown_parts",
                         "client_malformed_blocks", "client_all_unrenderable"]

    @MainActor @Test func renderedOrderIsHeroThenRenderableBlocks() throws {
        for name in names {
            let r = try ScreenFixture.response(name)
            let expected = (r.hasRenderableHero ? [r.hero!.id] : []) + r.renderableBlocks.map(\.id)
            #expect(ScreenBlockPresentation.renderedIDs(r) == expected, "\(name)")
            let rendered = ScreenBlockPresentation.renderedBlocks(r)
            #expect(rendered.allSatisfy { $0.isRenderable }, "\(name)")
            #expect(!rendered.contains { ScreenBlockPresentation.kind($0) == "unsupported" }, "\(name)")
        }
    }

    @MainActor @Test func fullFixtureKinds() throws {
        let r = try ScreenFixture.response("sleep_full")
        #expect(ScreenBlockPresentation.renderedBlocks(r).map(ScreenBlockPresentation.kind)
                == ["ring", "value_cards", "insight_slot", "breakdown", "chart_stacked", "list"])
    }

    @MainActor @Test func emptyScreenRendersNothing() throws {
        let r = try ScreenFixture.response("sleep_empty")
        #expect(ScreenBlockPresentation.renderedBlocks(r).isEmpty)
        let none = try ScreenFixture.response("client_all_unrenderable")
        #expect(ScreenBlockPresentation.renderedBlocks(none).isEmpty)
    }

    @MainActor @Test func iconMapping() {
        #expect(ScreenBlockPresentation.symbol(nil) == nil)
        for icon in [ScreenIcon.moon, .wake, .gauge, .watch, .ring, .phone] {
            #expect(ScreenBlockPresentation.symbol(icon)?.isEmpty == false)
        }
        #expect(ScreenIcon(rawValue: "teleport") == nil)
    }

    @MainActor @Test func stageColors() {
        #expect(ScreenBlockPresentation.stageColor(.deep) == Color.dsSleep)
        #expect(ScreenBlockPresentation.stageColor(.core) == Color.dsSleepStageCore)
        #expect(ScreenBlockPresentation.stageColor(.rem) == Color.dsCardio)
        #expect(ScreenBlockPresentation.stageColor(.unspecified) == Color.dsSleepUnspecified)
        #expect(ScreenBlockPresentation.stageColor(.awake) == Color.dsSleepStageAwake)
        #expect(ScreenBlockPresentation.stageColor(ScreenStage(raw: "lucid")) == Color.dsTextTertiary)
        // Same mapping SleepView's legend uses.
        #expect(ScreenBlockPresentation.stageColor(.deep) == SleepStageLegend.color(for: "Deep"))
        #expect(ScreenBlockPresentation.stageColor(.awake) == SleepStageLegend.color(for: "Awake"))
    }

    @MainActor @Test func asOfShownOnlyWhenDifferentFromScreenDate() {
        #expect(ScreenBlockPresentation.asOfText("2026-12-11", screenDate: "2026-12-11") == nil)
        #expect(ScreenBlockPresentation.asOfText(nil, screenDate: "2026-12-11") == nil)
        #expect(ScreenBlockPresentation.asOfText("garbage", screenDate: "2026-12-11") == nil)
        #expect(ScreenBlockPresentation.asOfText("2026-12-09", screenDate: "2026-12-11")?.isEmpty == false)
    }

    @MainActor @Test func preliminaryLabelRule() {
        let labels = ScreenLabels(preliminary: "предварительно")
        #expect(ScreenBlockPresentation.preliminaryText(state: .preliminary, labels: labels) == "предварительно")
        #expect(ScreenBlockPresentation.preliminaryText(state: .ready, labels: labels) == nil)
        #expect(ScreenBlockPresentation.preliminaryText(state: .preliminary, labels: nil) == nil)
        #expect(ScreenBlockPresentation.preliminaryText(state: .preliminary, labels: ScreenLabels(preliminary: "")) == nil)
    }

    @MainActor @Test func preliminaryFixtureHasLabelAndState() throws {
        let r = try ScreenFixture.response("sleep_preliminary")
        guard case .ring(let ring) = try #require(r.hero) else { Issue.record("no ring"); return }
        #expect(ScreenBlockPresentation.preliminaryText(state: ring.common.state, labels: r.labels) != nil)
    }

    @MainActor @Test func chartMarksKeepSeriesOrderAndGaps() {
        let common = ScreenBlockCommon(id: "c", title: nil, asOf: nil, state: .ready, action: nil)
        let block = ScreenChartStackedBlock(
            common: common, unit: .hours,
            series: [ScreenChartSeries(stage: "deep", kind: .deep, label: "D"),
                     ScreenChartSeries(stage: "rem", kind: .rem, label: "R")],
            points: [ScreenStackedPoint(date: "2026-12-10", values: ["rem": 1, "deep": 2], text: nil),
                     ScreenStackedPoint(date: "2026-12-11", values: ["rem": 3], text: nil),
                     ScreenStackedPoint(date: "bad", values: ["deep": 9], text: nil)],
            caption: nil, accessibilityLabel: nil)
        let marks = ScreenBlockPresentation.chartMarks(block)
        #expect(marks.map(\.stage) == ["deep", "rem", "rem"])
        #expect(marks.map(\.value) == [2, 1, 3])
        #expect(ScreenBlockPresentation.unitLabel(.unknown) == nil)
    }

    @MainActor @Test func chartSkipsOverflowAndRepeatedSeries() {
        let common = ScreenBlockCommon(id: "c", title: "T", asOf: nil, state: .ready, action: nil)
        let block = ScreenChartStackedBlock(
            common: common, unit: .hours,
            series: [ScreenChartSeries(stage: "deep", kind: .deep, label: "D"),
                     ScreenChartSeries(stage: "deep", kind: .deep, label: "D again"),
                     ScreenChartSeries(stage: "rem", kind: .rem, label: "R")],
            points: [ScreenStackedPoint(date: "2026-12-10", values: ["deep": 1e308, "rem": 1e308], text: nil),
                     ScreenStackedPoint(date: "2026-12-11", values: ["deep": 1, "rem": 2], text: "3 h")],
            caption: nil, accessibilityLabel: nil)
        let marks = ScreenBlockPresentation.chartMarks(block)
        #expect(marks.map(\.stage) == ["deep", "rem"])
        #expect(ScreenBlockPresentation.chartAccessibilityLabel(block) == "3 h")
    }

    @MainActor @Test func fixtureChartHasMarks() throws {
        let r = try ScreenFixture.response("sleep_full")
        for case .chartStacked(let c) in r.renderableBlocks {
            #expect(!ScreenBlockPresentation.chartMarks(c).isEmpty)
        }
    }

    @MainActor @Test func breakdownFractions() {
        func seg(_ v: Double) -> ScreenSegment { ScreenSegment(stage: "x", kind: .other, label: "x", value: v, valueText: "x") }
        #expect(ScreenBlockPresentation.fractions([seg(1), seg(3)]) == [0.25, 0.75])
        #expect(ScreenBlockPresentation.fractions([seg(0)]) == [0])
        #expect(ScreenBlockPresentation.fractions([]).isEmpty)
    }
}
