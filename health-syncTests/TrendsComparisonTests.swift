import Foundation
import Testing
@testable import health_sync

nonisolated struct TrendsComparisonTests {
    private func decode(_ json: String) throws -> ScreenResponse {
        try JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8))
    }

    private func comparisonBlock(_ id: String, payload: String) -> String {
        #"{"id":"\#(id)","type":"comparison","comparison":\#(payload)}"#
    }

    private func screen(_ blocks: [String]) -> String {
        #"{"key":"trends","enabled":true,"catalog":10,"blocks":[\#(blocks.joined(separator: ","))]}"#
    }

    private let stat = #"{"id":"s","type":"stat","stat":{"value_text":"1","label":"L"}}"#

    @Test func trendsRequestsCatalog10AndOthersKeepTheirs() {
        #expect(ServerClient.screenCatalog(for: "trends", params: ["days": "7"]) == 10)
        #expect(ServerClient.screenCatalog(for: "sleep") == 9)
        #expect(ServerClient.screenCatalog(for: "today") == 5)
        let items = ServerClient.screenQuery(params: ["days": "7"], lang: "ru",
                                             catalog: ServerClient.screenCatalog(for: "trends", params: ["days": "7"]))
        #expect(items.first { $0.name == "catalog" }?.value == "10")
    }

    @Test func v10FixtureDecodesInOrderWithComparisonRows() throws {
        let r = try ScreenFixture.response("v10_trends_ru")
        #expect(r.key == "trends" && r.enabled)
        #expect(r.blocks.map(ScreenBlockPresentation.kind) == ["callout", "comparison", "stat", "chart_line", "chart_line", "list"])
        guard case .comparison(let c) = r.blocks[1] else { Issue.record("not a comparison"); return }
        #expect(c.common.title == "По сравнению с предыдущими 7 днями")
        #expect(c.periodText == "4 декабря – 10 декабря")
        #expect(c.note == "Только завершённые дни; сегодняшний показан отдельно.")
        #expect(c.from == "2026-12-04" && c.previousTo == "2026-12-03")
        #expect(c.rows.map(\.id) == ["readiness", "sleep_duration", "energy", "steps", "exercise"])
        let first = c.rows[0]
        #expect(first.label == "Восстановление" && first.valueText == "72" && first.baselineText == "63")
        #expect(first.changeText == "+9" && first.status == .better && first.statusText == "Лучше")
        #expect(first.tone == .positive && first.trend == .up && first.coverageText == "6 из 7 дн.")
        #expect(first.days == 7 && first.daysWithData == 6 && first.previousDaysWithData == 7)
        #expect(first.navigation?.isNavigable == true)
        let second = c.rows[1]
        #expect(second.valueText == "6 ч 36 мин" && second.baselineText == "7 ч 24 мин" && second.changeText == "−48 мин")
        #expect(second.status == .worse && second.tone == .warning && second.trend == .down)
        #expect(second.coverageText == "5 из 7 дн.")
    }

    @Test func v10FixtureNewRowsDecodeAndNavigate() throws {
        let r = try ScreenFixture.response("v10_trends_ru")
        guard case .comparison(let c) = r.blocks[1] else { Issue.record("not a comparison"); return }
        let energy = c.rows[2], steps = c.rows[3], exercise = c.rows[4]
        #expect(energy.label == "Энергия к концу дня" && energy.valueText == "41" && energy.baselineText == "42")
        #expect(energy.changeText == "−1" && energy.status == .stable && energy.trend == .flat)
        #expect(steps.valueText == "6\u{00A0}120")
        #expect(steps.changeText == "−2\u{00A0}311")
        #expect(steps.status == .down && steps.tone == .neutral && steps.trend == .down)
        #expect(exercise.status == .insufficient && exercise.statusText == "Мало данных")
        #expect(exercise.valueText == nil && exercise.changeText == nil && exercise.baselineText == "24 мин")
        #expect(exercise.coverageText == "3 из 7 дн." && exercise.daysWithData == 3 && exercise.previousDaysWithData == 6)
        // Navigation reuses the existing destinations: Energy screen, metric details.
        #expect(ScreenNavigationMapper.destination(try #require(energy.navigation)) == .push(.energy))
        #expect(ScreenNavigationMapper.destination(try #require(steps.navigation))
                == .push(.metric(metric: "step_count", title: "Шаги", monitor: nil)))
        #expect(ScreenNavigationMapper.destination(try #require(exercise.navigation))
                == .push(.metric(metric: "apple_exercise_time", title: "Минуты упражнений", monitor: nil)))
        // No value: VoiceOver reads the baseline with its label, no "Сейчас" over nothing.
        let text = ScreenBlockPresentation.comparisonAccessibilityText(exercise)
        #expect(text == "Минуты упражнений, Раньше 24 мин, Мало данных, 3 из 7 дн.")
        #expect(!text.contains("Сейчас"))
    }

    @Test func chartCoverageTextIsDecoded() throws {
        let r = try ScreenFixture.response("v10_trends_ru")
        guard case .chartLine(let chart) = r.blocks[3] else { Issue.record("not a chart"); return }
        #expect(chart.coverageText == "3 из 7 дн.")
        let none = try decode(screen([#"{"id":"c","type":"chart_line","chart_line":{"unit":"score","series":[{"id":"a","label":"A"}],"points":[{"date":"2026-12-05","values":{"a":1}}],"coverage_text":7}}"#]))
        guard case .chartLine(let plain) = none.blocks[0] else { Issue.record("not a chart"); return }
        #expect(plain.coverageText == nil)
    }

    @Test func unknownStatusToneAndTrendFallBackToNeutral() throws {
        let row = #"{"id":"r","label":"L","status":"weird","status_text":"Что-то","tone":"loud","trend":"sideways","coverage_text":"1 из 7 дн."}"#
        let r = try decode(screen([comparisonBlock("c", payload: #"{"period_text":"P","rows":[\#(row)]}"#)]))
        guard case .comparison(let c) = r.blocks[0] else { Issue.record("dropped"); return }
        let parsed = c.rows[0]
        #expect(parsed.status == .stable && parsed.tone == .neutral && parsed.trend == nil)
        #expect(parsed.valueText == nil && parsed.baselineText == nil && parsed.changeText == nil)
    }

    @Test func insufficientRowMayLackValues() throws {
        let row = #"{"id":"r","label":"L","status":"insufficient","status_text":"Мало данных","days":7,"days_with_data":1,"previous_days_with_data":0}"#
        let r = try decode(screen([comparisonBlock("c", payload: #"{"period_text":"P","rows":[\#(row)]}"#)]))
        guard case .comparison(let c) = r.blocks[0] else { Issue.record("dropped"); return }
        #expect(c.rows[0].status == .insufficient)
        #expect(ScreenBlockPresentation.comparisonAccessibilityText(c.rows[0]) == "L, Мало данных")
    }

    @Test func comparisonWithoutRowsOrPeriodIsSkippedOthersRemain() throws {
        let row = #"{"id":"r","label":"L","status":"up","status_text":"Выше"}"#
        let r = try decode(screen([
            stat,
            comparisonBlock("noRows", payload: #"{"period_text":"P","rows":[]}"#),
            comparisonBlock("noPeriod", payload: #"{"rows":[\#(row)]}"#),
            #"{"id":"missing","type":"comparison"}"#,
            comparisonBlock("ok", payload: #"{"period_text":"P","rows":[\#(row),{"id":"bad","label":"X"}]}"#),
        ]))
        #expect(r.renderableBlocks.map(\.id) == ["s", "ok"])
        guard case .comparison(let c) = r.renderableBlocks[1] else { Issue.record("dropped"); return }
        #expect(c.rows.map(\.id) == ["r"])
    }

    @Test func incompleteNavigationIsDroppedRowStays() throws {
        let row = #"{"id":"r","label":"L","status":"up","status_text":"Выше","navigation":{"kind":"unknown_kind"}}"#
        let r = try decode(screen([comparisonBlock("c", payload: #"{"period_text":"P","rows":[\#(row)]}"#)]))
        guard case .comparison(let c) = r.blocks[0] else { Issue.record("dropped"); return }
        #expect(c.rows.count == 1)
        #expect(c.rows[0].navigation?.isNavigable != true)
    }

    @Test func accessibilityTextJoinsServerStringsInOrder() throws {
        let r = try ScreenFixture.response("v10_trends_ru")
        guard case .comparison(let c) = r.blocks[1] else { Issue.record("not a comparison"); return }
        #expect(ScreenBlockPresentation.comparisonAccessibilityText(c.rows[0])
                == "Восстановление, Сейчас 72, Раньше 63, Изменение +9, Лучше, 6 из 7 дн.")
    }

    @Test func unknownStatusForcesNeutralTone() throws {
        func row(_ status: String) -> String {
            #"{"period_text":"P","rows":[{"id":"r","label":"L","value_text":"1","status_text":"Text","coverage_text":"6/7","tone":"positive"\#(status)}]}"#
        }
        func parse(_ status: String) throws -> ScreenComparisonRow {
            let r = try decode(screen([comparisonBlock("c", payload: row(status))]))
            guard case .comparison(let c) = r.blocks[0] else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "x")) }
            return c.rows[0]
        }
        let unknown = try parse(#","status":"mystery""#)
        #expect(unknown.status == .stable && unknown.tone == .neutral)
        #expect(unknown.statusText == "Text" && unknown.coverageText == "6/7")
        let known = try parse(#","status":"better""#)
        #expect(known.status == .better && known.tone == .positive)
    }
}
