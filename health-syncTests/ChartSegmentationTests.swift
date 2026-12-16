import Foundation
import Testing
@testable import health_sync

nonisolated struct ChartSegmentationTests {
    private func day(_ iso: String) -> Date { DisplayFormat.isoDay(iso)! }

    @Test func paddedDateDomainAddsHalfDayEachSide() {
        let d = ["2026-12-07", "2026-12-10"].map(day)
        let dom = ScreenBlockPresentation.paddedDateDomain(d)
        #expect(dom?.lowerBound == d[0].addingTimeInterval(-43_200))
        #expect(dom?.upperBound == d[1].addingTimeInterval(43_200))
        #expect(ScreenBlockPresentation.paddedDateDomain([]) == nil)
    }

    @Test func singlePointIsOneRun() {
        #expect(ScreenBlockPresentation.segmentIDs([day("2026-12-07")]) == [0])
    }

    @Test func consecutiveDaysShareARun() {
        let d = ["2026-12-05", "2026-12-06", "2026-12-07"].map(day)
        #expect(ScreenBlockPresentation.segmentIDs(d) == [0, 0, 0])
    }

    @Test func threeDayGapBreaksTheLine() {
        let d = ["2026-12-07", "2026-12-10", "2026-12-11"].map(day)
        #expect(ScreenBlockPresentation.segmentIDs(d) == [0, 1, 1])
    }

    @Test func monthBoundaryIsConsecutive() {
        let d = ["2026-11-30", "2026-12-01", "2026-12-03"].map(day)
        #expect(ScreenBlockPresentation.segmentIDs(d) == [0, 0, 1])
    }

    @Test func valueMarksBreakAtMissingDaysAndIsolateSinglePoints() {
        let block = ScreenValueChartBlock(
            common: ScreenBlockCommon(id: "c", title: "T", asOf: nil, state: .ready, action: nil),
            unit: .number, series: [ScreenValueSeries(id: "a", label: "a", colorToken: nil)],
            points: [("2026-12-07", 1.0), ("2026-12-10", 2.0), ("2026-12-11", 3.0)]
                .map { ScreenValuePoint(date: $0.0, values: ["a": $0.1], text: nil) },
            area: false, stacked: false, axis: nil, band: nil, caption: nil, accessibilityLabel: nil, compact: false)
        let marks = ScreenBlockPresentation.valueMarks(block)
        #expect(marks.map(\.run) == [0, 1, 1])
        #expect(ScreenBlockPresentation.isolatedMarks(marks).count == 1)
    }

    @Test func middleAxisTickIsDroppedWhenCrowdingAnEnd() {
        let d = ["2026-12-05", "2026-12-06", "2026-12-15"].map(day)
        #expect(DashboardChartAxis.ticks(d, accessibilitySize: false).count == 2)
        let e = ["2026-12-05", "2026-12-10", "2026-12-15"].map(day)
        #expect(DashboardChartAxis.ticks(e, accessibilitySize: false).count == 3)
    }
}

nonisolated struct ComparisonLabelsTests {
    @Test func blockLevelLabelsReachRowsAndVoiceOver() throws {
        let r = try ScreenFixture.response("v10_trends_ru")
        guard case .comparison(let c) = r.blocks[1] else { Issue.record("not a comparison"); return }
        #expect(c.rows[0].valueLabel == "Сейчас" && c.rows[0].baselineLabel == "Раньше" && c.rows[0].changeLabel == "Изменение")
        let text = ScreenBlockPresentation.comparisonAccessibilityText(c.rows[0])
        #expect(text.contains("Сейчас 72, Раньше 63, Изменение +9"))
    }
}
