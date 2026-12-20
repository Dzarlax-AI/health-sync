import SwiftUI
import Testing
@testable import health_sync

@MainActor
struct IPadLayoutTests {
    @Test func paneWidths() {
        let portrait = DashboardLayout(viewport: 915, typeSize: .large)
        #expect(portrait.twoColumns && !portrait.splitToday)
        #expect(portrait.summaryWidth == 883)
        #expect(portrait.metricListWidth == 883 * 0.39)
        #expect(!DashboardLayout(viewport: 1071, typeSize: .large).splitToday)
        let first = DashboardLayout(viewport: 1072, typeSize: .large)
        #expect(first.splitToday && first.summaryWidth == 1040 * 0.33)
        let large = DashboardLayout(viewport: 1600, typeSize: .large)
        #expect(large.available == 1400 && large.summaryWidth == 420 && large.metricListWidth == 390)
        #expect(!DashboardLayout(viewport: 1366, typeSize: .accessibility1).splitToday)
    }

    @Test func selectionUsesTheRingIdentityAndItsOwnTarget() {
        let all = TodayChoice.builtIn
        #expect(TodayChoice.resolve(nil, in: all)?.id == "recovery")
        #expect(TodayChoice.resolve("sleep", in: all.reversed())?.id == "sleep")
        #expect(TodayChoice.resolve("gone", in: [all[2], all[0]])?.id == "sleep")
        #expect(TodayChoice.resolve(nil, in: []) == nil)
        #expect(TodayTarget(nil) == nil)
        let same = TodayChoice(id: "activity", target: all[0].target)
        #expect(TodayChoice.resolve("activity", in: [all[0], same]) == same)
        let nav = ScreenNavigation(label: "Test", target: .screen(key: "section", params: ["section": "cardio", "days": "7"]))
        #expect(TodayTarget(nav) == .section("cardio", 7))
        #expect(TodayTarget(.init(label: "Test", target: .screen(key: "sleep", params: [:]))) == .sleep)
    }

    @Test func allRowsSelectIndependentlyWithOneInlineDetail() throws {
        let json = """
        {"key":"today","catalog":5,"enabled":true,
         "hero":{"id":"hero","type":"ring_row","ring_row":{"items":[
           {"id":"same","title":"Energy","value_text":"62","navigation":{"kind":"open_screen","screen":"energy","label":"Energy"}}]}},
         "blocks":[{"id":"other","type":"ring_row","ring_row":{"items":[
           {"id":"same","title":"Sleep","value_text":"80","navigation":{"kind":"open_screen","screen":"sleep","label":"Sleep"}},
           {"id":"plain","title":"Plain","value_text":"1"}]}}]}
        """
        let response = try JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8))
        let blocks = ScreenBlockPresentation.renderedBlocks(response)
        let choices = TodayChoice.choices(in: response)
        #expect(choices.map(\.target) == [.energy(), .sleep])
        let second = try #require(choices.last)
        #expect(TodayChoice.resolve(second.selectionID, in: choices)?.target == .sleep)
        #expect(ScreenBlockPresentation.inlineDetailIndex(in: blocks) == 0)
        #expect(ScreenBlockPresentation.inlineDetailIndex(in: []) == nil)
    }

    @Test func rotationTransfersThePushAndIgnoresTheOldStacksDismissal() {
        var push = TodayPush(destination: AnyView(Text("Metric")), split: true)
        #expect(push.inDetail && !push.inSummary)
        push.split = false
        push.inDetail = false
        #expect(push.inSummary && !push.inDetail)
        push.split = true
        push.inSummary = false
        #expect(push.inDetail && !push.inSummary)
        push.inDetail = false
        #expect(push.destination == nil)
    }

    @Test func pullRefreshesOnlyTheMountedInlineTarget() async {
        let sessions = TodaySessions()
        var reads = 0
        sessions.inlineRefresh = (UUID(), .energy(7), { reads += 1 })
        await sessions.refreshInline(nil)
        await sessions.refreshInline(.energy(30))
        await sessions.refreshInline(.sleep)
        #expect(reads == 0)
        await sessions.refreshInline(.energy(7))
        #expect(reads == 1)
    }

    @Test func selectedMetricUsesNewMetadataAndDisappearsWithItsRow() throws {
        func summary(_ name: String, _ title: String) throws -> MetricSummary {
            let json = """
            {"name":"\(name)","display_name":"\(title)","units":"steps","count":3,"min":"2026-12-01","max":"2026-12-03"}
            """
            return try JSONDecoder().decode(MetricSummary.self, from: Data(json.utf8))
        }
        let selected = try summary("steps", "Old")
        let updated = try summary("steps", "New")
        let other = try summary("other", "Old")
        #expect(selected.refreshed(in: [other, updated])?.displayName == "New")
        #expect(selected.refreshed(in: [other]) == nil)
    }

    @Test func onlyShortOrphansKeepColumnWidth() {
        for height: CGFloat in [200, 201] {
            let frames = DashboardLayout.frames(width: 800, spacing: 16, cards: [true, true, true]) { i, _ in
                i == 2 ? height : 120
            }
            #expect(frames.last?.width == (height == 200 ? 392 : 800))
        }
    }

    private func chart(_ unit: ScreenUnit, _ points: [ScreenValuePoint]) -> ScreenValueChartBlock {
        .init(common: .init(id: "same", title: nil, asOf: nil, state: .ready, action: nil),
              unit: unit, series: [.init(id: "s", label: "Series", colorToken: nil)], points: points,
              area: false, stacked: false, axis: .init(min: 5, max: 10), band: nil,
              caption: nil, accessibilityLabel: nil, compact: false)
    }

    @Test func trendsPlacesEveryOccurrenceByType() {
        let common = ScreenBlockCommon(id: "same", title: nil, asOf: nil, state: .ready, action: nil)
        let headline = ScreenBlock.callout(.init(common: common, title: "Title", body: nil, badge: nil,
                                                lines: [], tone: nil, note: nil, navigation: nil, action: nil))
        let stat = ScreenBlock.stat(.init(common: common, valueText: "7", label: "Label",
                                          caption: nil, badge: nil, asOf: nil))
        let comparison = ScreenBlock.comparison(.init(common: common, from: nil, to: nil, previousFrom: nil,
                                                      previousTo: nil, periodText: "Week", note: nil, rows: []))
        let list = ScreenBlock.list(.init(common: common, rows: [], collapsed: false))
        let line = ScreenBlock.chartLine(chart(.score, []))
        let unknown = ScreenBlock.unsupported(id: "same", type: "future")
        let text = ScreenBlock.text(.init(common: common, title: nil, paragraphs: ["Extra"]))
        let blocks = [list, line, comparison, unknown, stat, headline, text, line, stat]
        let page = DashboardLayout(viewport: 1072, typeSize: .large)
        for width: CGFloat in [915, 1072] {
            let result = TrendsPlacement(blocks, page: DashboardLayout(viewport: width, typeSize: .large))
            #expect(result.split == (width == 1072))
            #expect(result.headlines == [headline])
            #expect(result.main == [line, unknown, text, line])
            #expect(result.stats.map(ScreenBlock.stat) == [stat, stat])
            #expect(result.comparisons.map(ScreenBlock.comparison) == [comparison])
            #expect(result.sections == [list])
        }
        #expect(!TrendsPlacement([], page: page).split)
        #expect(!TrendsPlacement([line, unknown], page: page).split)
        #expect(!TrendsPlacement([headline, comparison, stat, list], page: page).split)
        let accessible = DashboardLayout(viewport: 1366, typeSize: .accessibility1)
        #expect(!TrendsPlacement(blocks, page: accessible).split)
    }

    @Test func trendsPairsOnlyAdjacentChartsWithRoomForBoth() {
        let line = ScreenBlock.chartLine(chart(.score, []))
        let extra = ScreenBlock.unsupported(id: "future", type: "extra")
        let placement = TrendsPlacement([line, extra, line, line, line],
                                        page: DashboardLayout(viewport: 915, typeSize: .large))
        let minimum: CGFloat = 2 * 340 + .dsSpacing
        let singles = [0..<1, 1..<2, 2..<3, 3..<4, 4..<5]
        for days in [30, 90] {
            #expect(placement.rows(width: minimum - 1, period: days) == singles)
            #expect(placement.rows(width: minimum, period: days) == [0..<1, 1..<2, 2..<4, 4..<5])
        }
        #expect(placement.rows(width: 960, period: 7) == singles)
    }

    @Test func calendarAndGaps() throws {
        let week = try #require(TrendsWeek(end: "2024-03-01", period: 7))
        #expect(week.days.first == "2024-02-24" && week.days[5] == "2024-02-29")
        let points = [ScreenValuePoint(date: "2024-03-01", values: ["s": 8], text: "8 h"),
                      ScreenValuePoint(date: "2024-02-24", values: ["s": 6], text: "6 h")]
        let bars = ScreenBlock.chartLine(chart(.hours, points))
        let line = ScreenBlock.chartBar(chart(.score, points))
        let duration = try #require(week.rows(for: bars)?.first)
        #expect(duration.bars && duration.domain.lowerBound == 0)
        #expect(duration.fraction(0) == 0.6 && duration.marks[6]?.text == "8 h")
        #expect((1...5).allSatisfy { duration.fraction($0) == nil })
        let score = try #require(week.rows(for: line)?.first)
        #expect(!score.bars && score.domain.lowerBound == 5)
        #expect(score.connections.isEmpty)
        let adjacent = points + [ScreenValuePoint(date: "2024-02-29", values: ["s": 0], text: "0")]
        let joined = try #require(week.rows(for: .chartLine(chart(.score, adjacent)))?.first)
        #expect(joined.connections == [6] && joined.fraction(5) == 0)
        let groups = week.groups([bars, line, .chartLine(chart(.unknown, points)), bars])
        #expect(groups[0]?.rows.count == 2 && groups[3]?.rows.count == 1)
        #expect(week.rows(for: .chartBar(chart(.minutes, points + points))) == nil)
        for point in [ScreenValuePoint(date: "2024-02-23", values: ["s": 1], text: "1"),
                      .init(date: "2024-02-25", values: ["s": 1, "t": 2], text: "1"),
                      .init(date: "2024-02-26", values: ["s": 1], text: nil)] {
            #expect(week.rows(for: .chartLine(chart(.percent, points + [point]))) == nil)
        }
        for period in [30, 90] { #expect(TrendsWeek(end: "2024-03-01", period: period) == nil) }
        #expect(TrendsWeek(end: "2024-02-30", period: 7) == nil)
    }

    @Test func distinctSeriesWithOneValuePerDay() throws {
        let week = try #require(TrendsWeek(end: "2024-03-01", period: 7))
        let block = ScreenValueChartBlock(
            common: .init(id: "daily", title: nil, asOf: nil, state: .ready, action: nil), unit: .minutes,
            series: [.init(id: "a", label: "A", colorToken: nil), .init(id: "b", label: "B", colorToken: nil)],
            points: [.init(date: "2024-02-29", values: ["b": 4], text: "4 min"),
                     .init(date: "2024-03-01", values: ["a": 3], text: "3 min")],
            area: false, stacked: false, axis: nil, band: nil, caption: nil, accessibilityLabel: nil, compact: false)
        let rows = try #require(week.rows(for: .chartBar(block)))
        #expect(rows.map(\.series.id) == ["a", "b"])
        #expect(rows.first?.marks[5] == nil && rows.last?.marks[5]?.text == "4 min")
    }

    @Test func ambiguousWireDataPreservesTheOriginalChart() throws {
        let json = """
        {"key":"trends","enabled":true,"catalog":10,"date":"2024-03-01","blocks":[
          {"id":"duplicate","type":"chart_line","chart_line":{"unit":"score",
           "series":[{"id":"s","label":"Score"}],"points":[
             {"date":"2024-03-01","values":{"s":3},"text":"3"},
             {"date":"2024-03-01","values":{"s":4},"text":"4"}]}}
        ]}
        """
        let response = try JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8))
        let week = try #require(TrendsWeek(end: response.date, period: 7))
        let block = try #require(response.renderableBlocks.first)
        guard case .chartLine(let chart) = block else {
            Issue.record("Expected a line chart")
            return
        }
        #expect(chart.points.count == 1)
        #expect(week.groups([block]).isEmpty)
    }

    @Test func daySelection() {
        #expect(TrendsWeek.toggle(3, in: []) == [3])
        #expect(TrendsWeek.toggle(4, in: [3]) == [3, 4])
        #expect(TrendsWeek.toggle(2, in: [3, 4]) == [4, 2])
        #expect(TrendsWeek.toggle(3, in: [3, 4]) == [4])
    }
}
