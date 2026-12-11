import Foundation
import SwiftUI
import Testing
@testable import health_sync

@MainActor
struct ScreenBlockViewsV2Tests {
    private func catalog() throws -> ScreenResponse { try ScreenFixture.response("v2_catalog_all") }

    private func chart(_ id: String) throws -> ScreenValueChartBlock {
        for b in try catalog().blocks {
            switch b {
            case .chartLine(let c) where c.common.id == id: return c
            case .chartBar(let c) where c.common.id == id: return c
            default: continue
            }
        }
        throw ScreenTestError.missing(id)
    }

    private func makeChart(series: [String], points: [(String, [String: Double])], stacked: Bool = false,
                           axis: ScreenAxis? = nil, band: ScreenBand? = nil) -> ScreenValueChartBlock {
        ScreenValueChartBlock(
            common: ScreenBlockCommon(id: "c", title: "T", asOf: nil, state: .ready, action: nil),
            unit: .number, series: series.map { ScreenValueSeries(id: $0, label: $0, colorToken: nil) },
            points: points.map { ScreenValuePoint(date: $0.0, values: $0.1, text: nil) },
            area: false, stacked: stacked, axis: axis, band: band, caption: nil, accessibilityLabel: nil, compact: false)
    }

    private enum ScreenTestError: Error { case missing(String) }

    // MARK: Icons, units, colors, tones

    @Test func iconSymbolsMatchTheNativeScreens() {
        let expected: [ScreenIcon: String] = [
            .heart: "heart.fill", .waveform: "waveform.path.ecg", .lungs: "lungs.fill", .thermometer: "thermometer.medium",
            .drop: "drop.fill", .bed: "bed.double.fill", .safety: "cross.case", .trendUp: "chart.line.uptrend.xyaxis",
            .calendar: "calendar", .stack: "square.stack.3d.up", .leaf: "leaf.fill", .activity: "figure.run",
        ]
        for (icon, symbol) in expected { #expect(ScreenBlockPresentation.symbol(icon) == symbol, "\(icon)") }
        #expect(ScreenIcon(rawValue: "teleport") == nil)
        #expect(ScreenBlockPresentation.symbol(nil) == nil)
    }

    @Test func axisLabelsFollowTheUnit() {
        let en = Locale(identifier: "en_US")
        #expect(ScreenBlockPresentation.axisLabel(7.5, unit: .hours, locale: en) == "7.5")
        #expect(ScreenBlockPresentation.axisLabel(8, unit: .hours, locale: en) == "8")
        #expect(ScreenBlockPresentation.axisLabel(82, unit: .percent, locale: en) == "82%")
        #expect(ScreenBlockPresentation.axisLabel(36.6, unit: .celsius, locale: en) == "36.6°")
        #expect(ScreenBlockPresentation.axisLabel(2120.4, unit: .kcal, locale: en) == "2,120")
        #expect(ScreenBlockPresentation.axisLabel(54.4, unit: .bpm, locale: en) == "54")
        // Unknown unit: a plain number.
        #expect(ScreenBlockPresentation.axisLabel(42, unit: ScreenUnit(raw: "parsecs"), locale: en) == "42")
        #expect(ScreenBlockPresentation.axisLabel(.nan, unit: .number, locale: en) == "")
    }

    @Test func axisFormattingFollowsTheScreenLanguage() throws {
        func plain(_ s: String) -> String {
            s.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
        }
        let day = try #require(DisplayFormat.isoDay("2026-12-07"))
        let ru = ScreenBlockPresentation.axisLocale(lang: "ru")
        #expect(plain(DisplayFormat.day(day, style: .short, locale: ru)) == "7 дек.")
        #expect(plain(ScreenBlockPresentation.axisLabel(4000, unit: .kcal, locale: ru)) == "4 000")
        #expect(plain(ScreenBlockPresentation.axisLabel(7.5, unit: .hours, locale: ru)) == "7,5")
        let sr = ScreenBlockPresentation.axisLocale(lang: "sr")
        #expect(sr.language.script == .latin)
        #expect(DisplayFormat.day(day, style: .short, locale: sr).contains("dec"))
        #expect(ScreenBlockPresentation.axisLabel(4000, unit: .kcal, locale: sr) == "4.000")
        let en = ScreenBlockPresentation.axisLocale(lang: "en")
        #expect(DisplayFormat.day(day, style: .short, locale: en) == "Dec 7")
        #expect(ScreenBlockPresentation.axisLabel(4000, unit: .kcal, locale: en) == "4,000")
        // No or unusable language: the app locale.
        #expect(ScreenBlockPresentation.axisLocale(lang: nil) == DisplayFormat.locale)
        #expect(ScreenBlockPresentation.axisLocale(lang: "") == DisplayFormat.locale)
    }

    @Test func colorTokensMapToDesignSystemOrNeutral() {
        #expect(ScreenBlockPresentation.chartColor(token: "heart") == Color.dsHeart)
        #expect(ScreenBlockPresentation.chartColor(token: "SLEEP") == Color.dsSleep)
        #expect(ScreenBlockPresentation.chartColor(token: "#ff0000") == ScreenBlockPresentation.neutralSeriesColor(index: 0))
        #expect(ScreenBlockPresentation.chartColor(token: nil, index: 1) == ScreenBlockPresentation.neutralSeriesColor(index: 1))
        #expect(ScreenBlockPresentation.chartColor(token: "hologram") == Color.dsHorizonAccent)
    }

    @Test func toneMappings() {
        #expect(ScreenBlockPresentation.tileTone(.positive) == .favorable)
        #expect(ScreenBlockPresentation.tileTone(.warning) == .adverse)
        #expect(ScreenBlockPresentation.tileTone(.negative) == .adverse) // never red on a tile
        #expect(ScreenBlockPresentation.tileTone(.info) == .neutral)
        #expect(ScreenBlockPresentation.tileTone(nil) == .neutral)
        #expect(ScreenBlockPresentation.toneTextColor(.positive) == Color.dsGoodText)
        #expect(ScreenBlockPresentation.toneTextColor(.warning) == Color.dsWarnText)
        #expect(ScreenBlockPresentation.toneTextColor(.negative) == Color.dsDangerText)
        #expect(ScreenBlockPresentation.valueColor(.neutral) == nil && ScreenBlockPresentation.valueColor(nil) == nil)
        #expect(ScreenBlockPresentation.valueColor(.warning) == Color.dsWarnText)
        #expect(ScreenBlockPresentation.ringCaptionColor(.neutral) == Color.dsHorizonTextSecondary)
        #expect(ScreenBlockPresentation.ringCaptionColor(.positive) == Color.dsGoodText)
        #expect(ScreenBlockPresentation.ringAppearance(id: "energy") == .energy)
        #expect(ScreenBlockPresentation.ringAppearance(id: "sleep") == .sleep)
        #expect(ScreenBlockPresentation.ringAppearance(id: "readiness") == .recovery)
        #expect(ScreenBlockPresentation.ringAppearance(id: "new") == .recovery)
    }

    @Test func trendArrowReplacesTheIconOnlyForUpAndDown() {
        #expect(ScreenBlockPresentation.cardSymbol(icon: .gauge, trend: .up) == "arrow.up.right")
        #expect(ScreenBlockPresentation.cardSymbol(icon: .gauge, trend: .down) == "arrow.down.right")
        #expect(ScreenBlockPresentation.cardSymbol(icon: .gauge, trend: .flat) == ScreenBlockPresentation.symbol(.gauge))
        #expect(ScreenBlockPresentation.cardSymbol(icon: nil, trend: nil) == nil)
    }

    // MARK: Range bar

    @Test func rangeBarClampsAndMatchesTheNativeTile() throws {
        let inside = try #require(ScreenBlockPresentation.rangeBar(low: 48, high: 56, value: 54))
        #expect(inside.low > 0 && inside.high < 1 && inside.low < inside.dot && inside.dot < inside.high)
        let far = try #require(ScreenBlockPresentation.rangeBar(low: 48, high: 56, value: 500))
        #expect(far.dot == 1)
        let below = try #require(ScreenBlockPresentation.rangeBar(low: 48, high: 56, value: -500))
        #expect(below.dot == 0)
        #expect(ScreenBlockPresentation.rangeBar(low: 56, high: 48, value: 50) == nil)
        #expect(ScreenBlockPresentation.rangeBar(low: 48, high: 56, value: .infinity) == nil)
        #expect(ScreenBlockPresentation.rangeBar(nil) == nil)
        // A degenerate range still has width.
        let flat = try #require(ScreenBlockPresentation.rangeBar(low: 50, high: 50, value: 50))
        #expect(flat.low < flat.dot + 0.0001 && flat.high >= flat.low)
        // Same geometry as the native monitor tile.
        let tileJSON = #"{"key":"resting_hr","label":"x","value":54,"usual_low":48,"usual_high":56,"state":"usual","state_label":"","adverse":false}"#
        let tile = try JSONDecoder().decode(TodayMonitorTile.self, from: Data(tileJSON.utf8))
        let native = try #require(tile.rangePosition)
        #expect(native.low == inside.low && native.high == inside.high && native.dot == inside.dot)
    }

    @Test func tileTextHelpers() throws {
        guard case .tileGrid(let grid) = try catalog().blocks.first(where: { ScreenBlockPresentation.kind($0) == "tile_grid" }) else {
            Issue.record("no tiles"); return
        }
        let hr = grid.tiles[0]
        #expect(ScreenBlockPresentation.tileNote(hr) == "норма 48–56 · ночью")
        #expect(ScreenBlockPresentation.tileAccessibilityText(hr) == "Пульс покоя, 54 уд/мин, выше нормы, норма 48–56, ночью")
        #expect(ScreenBlockPresentation.tileNote(grid.tiles[1]) == "норма от −0,5 до +0,5 °C")
        #expect(ScreenTileGridView.rows(grid.tiles, columns: 2).map(\.count) == [2])
        #expect(ScreenTileGridView.rows(grid.tiles, columns: 1).map(\.count) == [1, 1])
    }

    // MARK: Charts

    @Test func missingValuesAreGapsNeverZero() throws {
        let block = makeChart(series: ["a", "b"], points: [
            ("2026-12-01", ["a": 1, "b": 5]), ("2026-12-02", ["a": 2]), ("2026-12-03", ["a": 3, "b": 6]),
            ("2026-12-04", ["a": .nan, "b": 7]),
        ])
        let marks = ScreenBlockPresentation.valueMarks(block)
        #expect(marks.filter { $0.series == "b" }.map(\.value) == [5, 6, 7])
        #expect(marks.filter { $0.series == "a" }.map(\.value) == [1, 2, 3])
        #expect(!marks.contains { $0.value == 0 })
        // The gap of b splits it in two runs; the single point after it is isolated.
        let b = marks.filter { $0.series == "b" }
        #expect(b.map(\.run) == [0, 1, 2] || b.map(\.run) == [0, 1, 1])
        #expect(b[0].segment != b[1].segment)
        #expect(ScreenBlockPresentation.isolatedMarks(marks).contains { $0.series == "b" && $0.value == 5 })
    }

    @Test func marksSkipUnreadableDatesAndRepeatedSeries() {
        let block = makeChart(series: ["a", "a"], points: [("garbage", ["a": 1]), ("2026-12-02", ["a": 2])])
        #expect(ScreenBlockPresentation.valueMarks(block).map(\.value) == [2])
        #expect(ScreenBlockPresentation.uniqueSeries(block).count == 1)
    }

    @Test func stackedBarOrderFollowsSeries() throws {
        let bar = try chart("all.bar")
        #expect(bar.stacked)
        let marks = ScreenBlockPresentation.valueMarks(bar)
        #expect(marks.prefix(2).map(\.series) == ["active", "rest"])
        #expect(marks.map(\.series) == ["active", "rest", "active", "rest"])
        // Reversing the series reverses the stack.
        let reversed = makeChart(series: ["rest", "active"], points: [("2026-12-10", ["active": 1, "rest": 2])], stacked: true)
        #expect(ScreenBlockPresentation.valueMarks(reversed).map(\.series) == ["rest", "active"])
        // Stacked totals widen the domain.
        let tall = makeChart(series: ["a", "b"], points: [("2026-12-10", ["a": 10, "b": 20])], stacked: true, axis: ScreenAxis(min: 0, max: 5))
        #expect(ScreenBlockPresentation.valueDomain(tall, isBar: true) == 0...30)
    }

    @Test func domainRules() throws {
        let line = try chart("all.line")
        // Both bounds from the server, band inside them.
        #expect(ScreenBlockPresentation.valueDomain(line, isBar: false) == 30...80)
        let nothing = makeChart(series: ["a"], points: [])
        #expect(ScreenBlockPresentation.valueDomain(nothing, isBar: false) == nil)
        let bars = makeChart(series: ["a"], points: [("2026-12-10", ["a": 4])])
        #expect(ScreenBlockPresentation.valueDomain(bars, isBar: true) == nil)
        let oneSided = makeChart(series: ["a"], points: [("2026-12-10", ["a": 40]), ("2026-12-11", ["a": 60])], axis: ScreenAxis(min: 0, max: nil))
        let d = try #require(ScreenBlockPresentation.valueDomain(oneSided, isBar: false))
        #expect(d.lowerBound == 0 && d.upperBound >= 60)
    }

    @Test func voiceOverLabelFallback() throws {
        var line = try chart("all.line")
        #expect(ScreenBlockPresentation.valueChartAccessibilityLabel(line) == "ВСР за 3 дня")
        let bar = try chart("all.bar") // no accessibility label: the newest point text
        #expect(ScreenBlockPresentation.valueChartAccessibilityLabel(bar) == "2 120 ккал")
        let noText = makeChart(series: ["a"], points: [("2026-12-10", ["a": 1])])
        #expect(ScreenBlockPresentation.valueChartAccessibilityLabel(noText) == "T")
        line = makeChart(series: ["a"], points: [("2026-12-10", ["a": 1])])
        #expect(ScreenBlockPresentation.valueChartAccessibilityLabel(line) == "T")
    }

    @Test func textRingAndRangeHelpers() throws {
        let text = ScreenTextBlock(common: ScreenBlockCommon(id: "t", title: nil, asOf: nil, state: .ready, action: nil),
                                   title: nil, paragraphs: ["one", "", "two"])
        #expect(ScreenBlockPresentation.paragraphs(text) == ["one", "two"])
        let r = try catalog()
        guard case .ringRow(let hero) = try #require(r.hero) else { Issue.record("no hero"); return }
        #expect(ScreenBlockPresentation.ringAccessibilityValue(hero.items[0]) == "82, хорошо")
        #expect(ScreenBlockPresentation.ringAccessibilityValue(hero.items[2]) == "64")
        #expect(ScreenBlockPresentation.rangeControlIndex(r) == 1)
        #expect(ScreenBlockPresentation.rangeControlIndex(ScreenResponse(key: "x", enabled: true)) == 0)
        #expect(ScreenBlockPresentation.rangeLabel(30) == String(localized: "30d"))
    }

    // MARK: Navigation

    private func nav(_ json: String) throws -> ScreenNavigation {
        let wrapped = #"{"key":"s","enabled":true,"blocks":[{"id":"x","type":"stat","navigation":\#(json),"stat":{"value_text":"1","label":"L"}}]}"#
        let r = try JSONDecoder().decode(ScreenResponse.self, from: Data(wrapped.utf8))
        guard case .stat(let b) = r.blocks[0], let n = b.common.navigation else { throw ScreenTestError.missing("navigation") }
        return n
    }

    @Test func tabScreensSwitchTabs() throws {
        for (screen, tab) in [("sleep", TabSelection.sleep), ("today", .today), ("trends", .trends)] {
            let n = try nav(#"{"kind":"open_screen","label":"L","screen":"\#(screen)"}"#)
            #expect(ScreenNavigationMapper.destination(n) == .tab(tab))
        }
        let days = try nav(#"{"kind":"open_screen","label":"L","screen":"trends","params":{"days":"30"}}"#)
        #expect(ScreenNavigationMapper.destination(days) == .tab(.trends))
    }

    @Test func pushedScreens() throws {
        #expect(ScreenNavigationMapper.destination(try nav(#"{"kind":"open_screen","label":"L","screen":"energy"}"#)) == .push(.energy))
        let rec = try nav(#"{"kind":"open_screen","label":"L","screen":"section","params":{"section":"recovery","days":"30"}}"#)
        #expect(ScreenNavigationMapper.destination(rec) == .push(.section("recovery")))
        // A section without its parameter, with a bad one, and an unknown screen go nowhere.
        #expect(ScreenNavigation(label: "L", target: .screen(key: "section", params: [:])).isNavigable == false)
        #expect(ScreenNavigation(label: "L", target: .screen(key: "section", params: ["section": "hologram"])).isNavigable == false)
        #expect(ScreenNavigationMapper.destination(ScreenNavigation(label: "L", target: .screen(key: "hologram", params: [:]))) == nil)
        #expect(ScreenNavigationMapper.destination(ScreenNavigation(label: "L", target: .metric(key: "", monitor: nil))) == nil)
    }

    @Test func metricRoutesAndMonitorContext() throws {
        let plain = try nav(#"{"kind":"open_metric","label":"Пульс","metric":"resting_heart_rate"}"#)
        #expect(ScreenNavigationMapper.destination(plain) == .push(.metric(metric: "resting_heart_rate", title: "Пульс", monitor: nil)))

        let r = try catalog()
        guard case .tileGrid(let grid) = try #require(r.blocks.first(where: { ScreenBlockPresentation.kind($0) == "tile_grid" })) else { return }
        // With a band.
        let hrNav = try #require(grid.tiles[0].navigation)
        guard case .push(.metric(let metric, let title, let monitor)) = try #require(ScreenNavigationMapper.destination(hrNav)) else {
            Issue.record("not a metric push"); return
        }
        #expect(metric == "resting_heart_rate" && title == "Пульс покоя")
        let ctx = ScreenNavigationMapper.monitorContext(try #require(monitor), fallbackTitle: title)
        #expect(ctx.key == "resting_hr" && ctx.label == "Пульс покоя" && ctx.valueText == "54 уд/мин")
        #expect(ctx.stateLabel == "выше нормы" && ctx.rangeText == "норма 48–56" && ctx.asOf == "2026-12-11")
        #expect(ctx.explanationKey == "resting_hr" && ctx.date == "2026-12-11" && ctx.band == 48...56)
        // Wrist temperature: no band, the header still has the range text.
        let wristNav = try #require(grid.tiles[1].navigation)
        guard case .push(.metric(_, _, let wrist)) = try #require(ScreenNavigationMapper.destination(wristNav)) else {
            Issue.record("not a metric push"); return
        }
        let wristCtx = ScreenNavigationMapper.monitorContext(try #require(wrist), fallbackTitle: nil)
        #expect(wristCtx.band == nil && wristCtx.rangeText == "норма от −0,5 до +0,5 °C" && wristCtx.explanationKey == nil)
        // A route is a value: hashable for NavigationLink(value:).
        #expect(Set([ScreenRoute.energy, .section("recovery"), .energy]).count == 2)
    }

    // MARK: Container state

    private final class Box {
        var fetches: [[String: String]] = []
        var blockedDays: Set<String> = []
        var emptyScreen = false
    }

    private func v2Data(days: String) throws -> Data {
        var d = try #require(JSONSerialization.jsonObject(with: ScreenFixture.data("v2_catalog_all")) as? [String: Any])
        d["params"] = ["days": days]
        var range = try #require(d["range"] as? [String: Any])
        range["selected"] = Int(days)
        d["range"] = range
        return try JSONSerialization.data(withJSONObject: d)
    }

    private func model(_ box: Box) -> (ServerScreenContainerModel, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("container-\(UUID().uuidString)", isDirectory: true)
        let cache = ScreenCache(baseURL: dir)
        let defaults = UserDefaults(suiteName: "container-\(UUID().uuidString)")!
        let account = ScreenCache.accountKey(forFingerprint: "a")
        let model = ServerScreenContainerModel(key: "sleep") { key, params in
            ServerScreenHost(key: key, params: params, cache: cache,
                             fetch: { p in
                                 box.fetches.append(p)
                                 if box.blockedDays.contains(p["days"] ?? "30") { throw URLError(.notConnectedToInternet) }
                                 let data = try self.v2Data(days: p["days"] ?? "30")
                                 return ScreenPayload(response: try JSONDecoder().decode(ScreenResponse.self, from: data),
                                                      data: data, account: account, requestParams: p)
                             },
                             accountKey: { account }, now: { Date(timeIntervalSince1970: 1_800_000_000) }, defaults: defaults,
                             sleeper: { _ in throw CancellationError() })
        }
        return (model, dir)
    }

    @Test func legacyIsShownWhileTheHostHasNothing() async {
        let box = Box()
        box.blockedDays = ["30"]
        let (model, dir) = model(box)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(model.renderable == nil && !model.isShowingServerScreen)
        await model.run()
        #expect(model.renderable == nil && !model.isShowingServerScreen) // failed with no snapshot: legacy stays
    }

    @Test func serverContentIsShownWhenRenderable() async {
        let box = Box()
        let (model, dir) = model(box)
        defer { try? FileManager.default.removeItem(at: dir) }
        await model.run()
        #expect(model.isShowingServerScreen)
        #expect(model.renderable?.0.key == "sleep" && model.renderable?.savedAt == nil)
        #expect(model.renderable?.0.hasRenderableHero == true)
    }

    @Test func rangeChangeSwitchesIdentityAndKeepsPreviousContent() async throws {
        let box = Box()
        let (model, dir) = model(box)
        defer { try? FileManager.default.removeItem(at: dir) }
        await model.run()
        let range = try #require(model.renderable?.0.range)
        #expect(model.displayedRange(range) == 30)
        let before = model.generation

        // The new period cannot load: the previous content stays visible.
        box.blockedDays = ["90"]
        model.selectRange(range, value: 90)
        #expect(model.generation == before + 1)
        #expect(model.host.params == ["days": "90"])
        #expect(model.displayedRange(range) == 90) // the pick, until the response is in
        #expect(model.isShowingServerScreen && model.renderable?.0.range?.selected == 30)
        await model.run()
        #expect(model.renderable?.0.range?.selected == 30) // still the old content
        #expect(box.fetches.last == ["days": "90"])

        // It answers: the new content replaces the old.
        box.blockedDays = []
        await model.refresh()
        #expect(model.renderable?.0.range?.selected == 90 && model.renderable?.savedAt == nil)
        let range90 = try #require(model.renderable?.0.range)
        #expect(model.displayedRange(range90) == 90)

        // Going back uses the stored copy of that identity at once.
        box.blockedDays = ["30"]
        model.selectRange(range90, value: 30)
        #expect(model.renderable?.0.range?.selected == 30)
        // Selecting the shown value again does nothing.
        let generation = model.generation
        let range30 = try #require(model.renderable?.0.range)
        model.selectRange(range30, value: 30)
        #expect(model.generation == generation)
        // An option the server did not offer is ignored.
        model.selectRange(range30, value: 14)
        #expect(model.generation == generation)
    }
}
