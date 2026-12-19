import Foundation
import Testing
@testable import health_sync

nonisolated struct ScreenModelsV2Tests {
    // MARK: Fixtures

    @Test func catalogAllDecodesEveryBlockAndViewField() throws {
        let r = try ScreenFixture.response("v2_catalog_all")
        #expect(r.key == "sleep" && r.enabled && r.catalog == 2)
        #expect(r.params == ["days": "30"])
        #expect(r.range == ScreenRange(param: "days", options: [7, 30, 90], selected: 30))
        #expect(r.refreshAfterSeconds == 60 && r.refreshInterval == 60)
        guard case .ringRow(let hero) = try #require(r.hero) else { Issue.record("hero is not a ring_row"); return }
        #expect(!hero.items.isEmpty && hero.items.count <= 3)
        #expect(r.wireBlockCount == 9 && r.renderableBlocks.count == 9)
        #expect(r.blocks.map(\.id) == ["all.callout", "all.stat", "all.text", "all.line", "all.bar", "all.tiles", "all.list", "all.cards", "all.slot"])
        let kinds = r.blocks.map(ScreenBlockPresentation.kind)
        #expect(kinds == ["callout", "stat", "text", "chart_line", "chart_bar", "tile_grid", "list", "value_cards", "insight_slot"])
        guard case .success = ScreenOutcome.classify(r, expectedKey: "sleep") else { Issue.record("not a success"); return }
        // The wrist temperature tile carries a monitor without a band; the resting HR one has a band.
        guard case .tileGrid(let grid) = r.blocks[5] else { Issue.record("not tiles"); return }
        for tile in grid.tiles {
            guard case .metric(_, let monitor) = tile.navigation?.target, let monitor else { continue }
            #expect((monitor.band != nil) == (monitor.key != "wrist_temp"))
        }
        #expect(grid.tiles.contains { $0.navigation != nil })
    }

    @Test func todayHeroKeepsAllThreeRingsWithNavigationAndExplanation() throws {
        let r = try ScreenFixture.response("v2_today_ring_row_hero")
        #expect(r.key == "today" && r.refreshInterval == 120 && r.catalog == 2)
        guard case .ringRow(let hero) = try #require(r.hero) else { Issue.record("hero is not a ring_row"); return }
        #expect(r.hasRenderableHero && r.heroOnWire)
        #expect(hero.items.map(\.id) == ["readiness", "sleep", "energy"])
        #expect(hero.items.map(\.valueText) == ["82", "7 ч 12 мин", "64"])
        #expect(hero.items.map(\.fraction) == [0.82, 0.94, 0.64])
        #expect(hero.items.map(\.tone) == [.positive, .neutral, .info])
        #expect(hero.items.map { $0.action?.key } == ["readiness", "sleep_duration", "energy"])
        #expect(hero.items[0].navigation == ScreenNavigation(label: "Открыть восстановление",
                                                             target: .screen(key: "section", params: ["section": "recovery"])))
        #expect(hero.items[1].navigation?.target == .screen(key: "sleep", params: [:]))
        #expect(hero.items[2].navigation?.target == .screen(key: "energy", params: [:]))
        // Body: callout with an action, today slot, list row with open_metric, monitor tiles, recovery slot.
        #expect(r.renderableBlocks.map(\.id) == ["today.verdict", "today.insight_ai", "today.highlights", "today.monitor", "today.insight_server"])
        guard case .insightSlot(let slot) = r.blocks[1] else { Issue.record("not a slot"); return }
        #expect(slot.slot == "today")
        guard case .list(let list) = r.blocks[2] else { Issue.record("not a list"); return }
        #expect(list.rows[0].tone == .positive && list.rows[0].icon == .heart)
        #expect(list.rows[0].navigation?.target == .metric(key: "resting_heart_rate", monitor: nil))
        guard case .tileGrid(let grid) = r.blocks[3] else { Issue.record("not tiles"); return }
        #expect(grid.tiles.map(\.id) == ["resting_hr", "hrv"])
        #expect(grid.tiles[0].range == ScreenTileRange(low: 48, high: 58, value: 52))
        guard case .metric(let metric, let monitor) = try #require(grid.tiles[0].navigation).target else { Issue.record("not a metric"); return }
        #expect(metric == "resting_heart_rate" && monitor?.key == "resting_hr" && monitor?.band == ScreenBand(low: 48, high: 58))
        #expect(monitor?.explanationKey == "resting_hr" && monitor?.explanationDate == "2026-12-11")
        // A tile may carry an action without a navigation.
        #expect(grid.tiles[1].navigation == nil && grid.tiles[1].action?.key == "hrv")
    }

    /// The server's current Today (catalog 5): three rings, the stress pill and the night card
    /// reach the app through blocks it already knows.
    @Test func todayWithLoadRingStressAndNightUsesKnownBlocks() throws {
        let r = try ScreenFixture.response("v5_today_composed")
        #expect(r.key == "today" && r.catalog == 5 && r.hasRenderableHero)
        guard case .ringRow(let hero) = try #require(r.hero) else { Issue.record("hero is not a ring_row"); return }
        #expect(hero.items.map(\.id) == ["energy", "activity", "sleep"])
        // A load above a usual day keeps its percent; only the arc is full.
        #expect(hero.items.map(\.valueText) == ["62", "146%", "82"])
        #expect(hero.items.map(\.fraction) == [0.62, 1, 0.82])
        #expect(ScreenBlockPresentation.ringAppearance(id: "activity") == .activity)
        #expect(r.renderableBlocks.count == r.wireBlockCount)
        #expect(Array(r.renderableBlocks.map(\.id).prefix(4)) == ["today.stress", "today.verdict", "today.insight", "today.night"])
        guard case .callout(let stress) = r.blocks[0] else { Issue.record("not a callout"); return }
        #expect(stress.badge?.text == "Выше обычного")
        guard case .list(let night) = r.blocks[3] else { Issue.record("not a list"); return }
        #expect(night.rows.map(\.valueText) == ["72 из 100", "7 ч 12 мин", "45 мс", "52 уд/мин"])
        #expect(night.rows[1].navigation?.target == .screen(key: "sleep", params: [:]))
        #expect(night.rows[0].navigation?.target == .screen(key: "section", params: ["section": "recovery"]))
        #expect(night.rows.allSatisfy { $0.icon != nil })
    }

    @Test func unknownV2PartsAreSkippedAndTheRestKeepsOrder() throws {
        let r = try ScreenFixture.response("client_v2_unknown_parts")
        #expect(r.catalog == 7 && r.wireBlockCount == 4)
        // The hero ring keeps its value; the open_url navigation is dropped, the unknown field ignored.
        guard case .ringRow(let hero) = try #require(r.hero) else { Issue.record("hero is not a ring_row"); return }
        #expect(hero.items.count == 1 && hero.items[0].valueText == "7 ч" && hero.items[0].navigation == nil)
        #expect(r.blocks[0] == .unsupported(id: "u.future", type: "heatmap_v3"))
        #expect(r.blocks[3] == .unsupported(id: "u.slot", type: "insight_slot"))
        #expect(r.renderableBlocks.map(\.id) == ["u.stat", "u.line"])
        // Unknown screen in a block navigation: dropped, block stays; unknown badge tone is neutral.
        guard case .stat(let stat) = r.blocks[1] else { Issue.record("not a stat"); return }
        #expect(stat.common.navigation == nil && stat.badge == ScreenBadge(text: "выше", tone: .neutral))
        // Unknown unit and color token: the chart stays, the unit is unknown.
        guard case .chartLine(let line) = r.blocks[2] else { Issue.record("not a line"); return }
        #expect(line.unit == .unknown && line.series[0].colorToken == "chartreuse" && line.points.count == 1)
        // Inconsistent range and a negative hint are dropped.
        #expect(r.range == nil && r.refreshAfterSeconds == -5 && r.refreshInterval == nil)
        guard case .success = ScreenOutcome.classify(r, expectedKey: "sleep") else { Issue.record("not a success"); return }
    }

    @Test func malformedV2PartsAreDroppedAndNothingThrows() throws {
        let r = try ScreenFixture.response("client_v2_malformed")
        #expect(r.wireBlockCount == 6)
        // Four rings: the first three stay.
        guard case .ringRow(let hero) = try #require(r.hero) else { Issue.record("hero is not a ring_row"); return }
        #expect(hero.items.map(\.id) == ["a", "b", "c"])
        #expect(r.blocks.map(\.id) == ["m.tiles", "m.nav", "m.text", "m.fraction", "m.band", "m.band"])
        #expect(r.renderableBlocks.map(ScreenBlockPresentation.kind) == ["tile_grid", "callout", "ring", "chart_bar"])
        // Tile without a title is dropped, the other one stays.
        guard case .tileGrid(let grid) = r.blocks[0] else { Issue.record("not tiles"); return }
        #expect(grid.tiles.map(\.title) == ["Дубль"])
        // Incomplete navigation dropped, callout stays.
        guard case .callout(let callout) = r.blocks[1] else { Issue.record("not a callout"); return }
        #expect(callout.navigation == nil && callout.title == "Вердикт")
        // Blank paragraphs only: unsupported.
        #expect(r.blocks[2] == .unsupported(id: "m.text", type: "text"))
        // Fraction outside 0...1: no arc.
        guard case .ring(let ring) = r.blocks[3] else { Issue.record("not a ring"); return }
        #expect(ring.fraction == nil)
        // Reversed band dropped; stat without value_text unsupported.
        guard case .chartBar(let bar) = r.blocks[4] else { Issue.record("not a bar"); return }
        #expect(bar.band == nil)
        #expect(r.blocks[5] == .unsupported(id: "m.band", type: "stat"))
    }

    // MARK: Helpers

    private func response(blocks: String, extra: String = "") throws -> ScreenResponse {
        let json = #"{"key":"today","enabled":true,"blocks":\#(blocks)\#(extra)}"#
        return try JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8))
    }

    private func navigation(_ nav: String) throws -> ScreenNavigation? {
        let r = try response(blocks: #"[{"id":"c","type":"callout","callout":{"title":"T","navigation":\#(nav)}}]"#)
        guard case .callout(let c) = r.blocks[0] else { Issue.record("callout dropped"); return nil }
        return c.navigation
    }

    // MARK: Navigation

    @Test func openScreenFollowsTheClosedTable() throws {
        func screen(_ s: String, _ params: String = "") throws -> ScreenNavigation? {
            let p = params.isEmpty ? "" : #","params":\#(params)"#
            return try navigation(#"{"kind":"open_screen","label":"L","screen":"\#(s)"\#(p)}"#)
        }
        #expect(try screen("sleep")?.target == .screen(key: "sleep", params: [:]))
        #expect(try screen("today") != nil)
        #expect(try screen("section", #"{"section":"recovery"}"#)?.target == .screen(key: "section", params: ["section": "recovery"]))
        #expect(try screen("section", #"{"section":"cardio","days":"90"}"#) != nil)
        #expect(try screen("energy", #"{"days":"14"}"#) != nil)
        #expect(try screen("trends", #"{"days":"30"}"#) != nil)
        // Outside the table.
        #expect(try screen("recovery") == nil)
        #expect(try screen("section") == nil)
        #expect(try screen("section", #"{"section":"mind"}"#) == nil)
        #expect(try screen("trends", #"{"days":"14"}"#) == nil)
        #expect(try screen("energy", #"{"days":"90"}"#) == nil)
        #expect(try screen("sleep", #"{"days":"7"}"#) == nil)
        #expect(try screen("trends", #"{"bogus":"1"}"#) == nil)
        #expect(try screen("trends", #"{"days":7}"#) == nil)
        // Incomplete or foreign.
        #expect(try navigation(#"{"kind":"open_screen","label":"L"}"#) == nil)
        #expect(try navigation(#"{"kind":"open_screen","screen":"sleep"}"#) == nil)
        #expect(try navigation(#"{"kind":"open_screen","label":"L","screen":"sleep","metric":"x"}"#) == nil)
        #expect(try navigation(#"{"kind":"open_url","label":"L","url":"https://example.invalid"}"#) == nil)
    }

    @Test func openMetricAndMonitorPairs() throws {
        let hr = #"{"key":"resting_hr","title":"T","band":{"low":48,"high":58},"as_of":"2026-12-11"}"#
        #expect(try navigation(#"{"kind":"open_metric","label":"L","metric":"resting_heart_rate"}"#)?.target == .metric(key: "resting_heart_rate", monitor: nil))
        let kept = try navigation(#"{"kind":"open_metric","label":"L","metric":"resting_heart_rate","monitor":\#(hr)}"#)
        guard case .metric(_, let monitor) = try #require(kept).target else { Issue.record("not a metric"); return }
        #expect(monitor?.band == ScreenBand(low: 48, high: 58) && monitor?.asOf == "2026-12-11")
        // Wrong pair, unknown key, missing metric.
        #expect(try navigation(#"{"kind":"open_metric","label":"L","metric":"heart_rate_variability","monitor":\#(hr)}"#) == nil)
        #expect(try navigation(#"{"kind":"open_metric","label":"L","metric":"x","monitor":{"key":"bogus"}}"#) == nil)
        #expect(try navigation(#"{"kind":"open_metric","label":"L"}"#) == nil)
        #expect(try navigation(#"{"kind":"open_metric","label":"L","metric":"resting_heart_rate","screen":"sleep"}"#) == nil)
        // A band that is not a valid range drops the navigation, as the server would reject it.
        #expect(try navigation(#"{"kind":"open_metric","label":"L","metric":"resting_heart_rate","monitor":{"key":"resting_hr","band":{"low":9,"high":1}}}"#) == nil)
        // wrist_temp: kept without a band, dropped with one.
        #expect(try navigation(#"{"kind":"open_metric","label":"L","metric":"wrist_temperature","monitor":{"key":"wrist_temp","range_text":"x"}}"#) != nil)
        #expect(try navigation(#"{"kind":"open_metric","label":"L","metric":"wrist_temperature","monitor":{"key":"wrist_temp","band":{"low":1,"high":2}}}"#) == nil)
        // The five monitor keys map to their metrics.
        for (key, metric) in ScreenNavigationTargets.monitorMetrics {
            #expect(try navigation(#"{"kind":"open_metric","label":"L","metric":"\#(metric)","monitor":{"key":"\#(key)"}}"#) != nil, "\(key)")
        }
    }

    @Test func explanationActionSurvivesNextToANavigation() throws {
        let r = try response(blocks: #"""
        [{"id":"c","type":"callout","callout":{"title":"T",
          "navigation":{"kind":"open_screen","label":"L","screen":"sleep"},
          "action":{"kind":"open_explanation","key":"readiness","date":"2026-12-11","label":"Why"}}},
         {"id":"c2","type":"callout","navigation":{"kind":"open_screen","label":"L","screen":"nope"},
          "callout":{"title":"T","action":{"kind":"open_explanation","key":"readiness","date":"2026-12-11","label":"Why"}}}]
        """#)
        guard case .callout(let both) = r.blocks[0], case .callout(let onlyAction) = r.blocks[1] else { Issue.record("not callouts"); return }
        #expect(both.navigation?.target == .screen(key: "sleep", params: [:]) && both.action?.key == "readiness")
        // Bad navigation dropped, the explanation and the block stay.
        #expect(onlyAction.common.navigation == nil && onlyAction.action?.label == "Why" && r.blocks[1].isRenderable)
    }

    // MARK: Existing types, additive fields

    @Test func listRowsAndValueCardsGainOptionalFields() throws {
        let r = try response(blocks: #"""
        [{"id":"l","type":"list","list":{"rows":[
           {"title":"A","tone":"warning","navigation":{"kind":"open_screen","label":"L","screen":"today"},
            "action":{"kind":"open_explanation","key":"k","date":"2026-12-11","label":"Why"}},
           {"title":"B"}]}},
         {"id":"v","type":"value_cards","value_cards":{"items":[
           {"title":"A","value_text":"1","tone":"negative","trend":"down","icon":"trend_up",
            "navigation":{"kind":"open_metric","label":"L","metric":"x"}},
           {"title":"B","value_text":"2","trend":"sideways","tone":""}]}}]
        """#)
        guard case .list(let list) = r.blocks[0], case .valueCards(let cards) = r.blocks[1] else { Issue.record("wrong blocks"); return }
        #expect(list.rows[0].tone == .warning && list.rows[0].navigation != nil && list.rows[0].action?.key == "k")
        #expect(list.rows[1].tone == nil && list.rows[1].navigation == nil && list.rows[1].action == nil)
        #expect(cards.items[0].tone == .negative && cards.items[0].trend == .down && cards.items[0].icon == .trendUp)
        #expect(cards.items[0].navigation?.target == .metric(key: "x", monitor: nil))
        #expect(cards.items[1].tone == nil && cards.items[1].trend == nil)
    }

    @Test func newIconsAndUnitsAreClosedWithAFallback() {
        for key in ["heart", "activity", "leaf", "energy", "thermometer", "lungs", "bolt", "walk", "waveform", "drop", "bed",
                    "safety", "trend_up", "calendar", "stack"] {
            #expect(ScreenIcon(rawValue: key) != nil, "\(key)")
        }
        #expect(ScreenIcon(rawValue: "teleport") == nil)
        let units: [(String, ScreenUnit)] = [("percent", .percent), ("score", .score), ("bpm", .bpm), ("ms", .ms), ("count", .count),
                                             ("kcal", .kcal), ("steps", .steps), ("km", .km), ("celsius", .celsius), ("number", .number),
                                             ("hours", .hours), ("minutes", .minutes), ("furlongs", .unknown)]
        for (raw, unit) in units { #expect(ScreenUnit(raw: raw) == unit, "\(raw)") }
    }

    // MARK: New blocks, required fields

    @Test func newBlocksNeedTheirRequiredFields() throws {
        let r = try response(blocks: #"""
        [{"id":"a","type":"stat","stat":{"value_text":"1","label":""}},
         {"id":"b","type":"callout","callout":{"body":"x"}},
         {"id":"c","type":"tile_grid","tile_grid":{"tiles":[{"id":"t","title":"T"}]}},
         {"id":"d","type":"ring_row","ring_row":{"items":[{"id":"r","title":"R"}]}},
         {"id":"e","type":"chart_line","chart_line":{"unit":"bpm","series":[{"id":"s","label":"S"}]}},
         {"id":"f","type":"chart_bar","chart_bar":{"unit":"bpm","series":[],"points":[]}},
         {"id":"g","type":"chart_line","chart_line":{"series":[{"id":"s","label":"S"}],"points":[]}},
         {"id":"h","type":"text"},
         {"id":"i","type":"ring_row"}]
        """#)
        #expect(r.renderableBlocks.isEmpty && r.wireBlockCount == 9)
    }

    @Test func chartsDropBadPointsAndKeepGaps() throws {
        let r = try response(blocks: #"""
        [{"id":"c","type":"chart_bar","chart_bar":{"unit":"kcal","stacked":true,"area":true,"compact":true,
          "axis":{"min":0,"max":10},
          "series":[{"id":"a","label":"A"},{"id":"a","label":"Dup"},{"id":"b","label":"B","color_token":"cardio"}],
          "points":[{"date":"2026-12-10","values":{"a":1,"zzz":9}},
                    {"date":"2026-12-10","values":{"a":2}},
                    {"date":"2026-13-40","values":{"a":2}},
                    {"date":"2026-12-11","values":{"b":3},"text":"3 kcal"},
                    {"date":"2026-12-12"}]}}]
        """#)
        guard case .chartBar(let c) = r.blocks[0] else { Issue.record("not a bar"); return }
        #expect(c.series.map(\.id) == ["a", "b"] && c.stacked && c.area && c.compact && c.unit == .kcal)
        #expect(c.axis == ScreenAxis(min: 0, max: 10))
        // Duplicate date, bad date and a point without values are dropped; unknown series values are dropped; a missing key stays a gap.
        #expect(c.points.map(\.date) == ["2026-12-10", "2026-12-11"])
        #expect(c.points[0].values == ["a": 1] && c.points[1].values == ["b": 3] && c.points[1].text == "3 kcal")
        // `stacked` only means something on a bar.
        let line = try response(blocks: #"[{"id":"l","type":"chart_line","chart_line":{"unit":"bpm","stacked":true,"axis":{"min":5,"max":1},"series":[{"id":"a","label":"A"}],"points":[]}}]"#)
        guard case .chartLine(let l) = line.blocks[0] else { Issue.record("not a line"); return }
        #expect(!l.stacked && l.axis == nil && l.points.isEmpty)
    }

    @Test func heroOtherThanRingOrRingRowIsDropped() throws {
        let list = try response(blocks: "[]", extra: #","hero":{"id":"h","type":"list","list":{"rows":[{"title":"A"}]}}"#)
        #expect(list.hero == nil && list.heroOnWire && !list.hasRenderableHero)
        let stat = try response(blocks: "[]", extra: #","hero":{"id":"h","type":"stat","stat":{"value_text":"1","label":"L"}}"#)
        #expect(stat.hero == nil)
        let ring = try response(blocks: "[]", extra: #","hero":{"id":"h","type":"ring","ring":{"value_text":"1","caption":"c"}}"#)
        #expect(ring.hasRenderableHero)
        let broken = try response(blocks: "[]", extra: #","hero":{"id":"h","type":"ring_row","ring_row":{"items":[]}}"#)
        #expect(broken.hero == nil && broken.heroOnWire)
    }

    // MARK: View fields

    @Test func rangeIsKeptOnlyWhenConsistent() throws {
        func range(_ json: String) throws -> ScreenRange? {
            try response(blocks: "[]", extra: #","range":\#(json)"#).range
        }
        #expect(try range(#"{"param":"days","options":[7,30,90],"selected":30}"#) == ScreenRange(param: "days", options: [7, 30, 90], selected: 30))
        #expect(try range(#"{"param":"section","options":[7,30],"selected":7}"#) == nil)
        #expect(try range(#"{"param":"days","options":[7,30],"selected":90}"#) == nil)
        #expect(try range(#"{"param":"days","options":[],"selected":7}"#) == nil)
        #expect(try range(#"{"param":"days","options":[0,7],"selected":7}"#) == nil)
        #expect(try range(#"{"param":"days","options":[7]}"#) == nil)
        #expect(try range(#""nope""#) == nil)
    }

    @Test func refreshIntervalIsClampedTo30To900() throws {
        func interval(_ seconds: String) throws -> TimeInterval? {
            try response(blocks: "[]", extra: #","refresh_after_seconds":\#(seconds)"#).refreshInterval
        }
        #expect(try interval("1") == 30)
        #expect(try interval("30") == 30)
        #expect(try interval("120") == 120)
        #expect(try interval("5000") == 900)
        #expect(try interval("0") == nil)
        #expect(try interval("-5") == nil)
        #expect(try response(blocks: "[]").refreshInterval == nil)
    }

    @Test func echoedParamsAreKeptWithoutEmptyEntries() throws {
        let r = try response(blocks: "[]", extra: #","catalog":2,"params":{"days":"7","":"x","empty":""}"#)
        #expect(r.params == ["days": "7"])
        #expect(try response(blocks: "[]").params == nil)
    }

    @Test func energyDetailsFixtureUsesDisclosure() throws {
        let screen = try ScreenFixture.response("v3_energy_details")
        #expect(screen.key == "energy" && screen.catalog == 3)
        guard case .list(let list) = screen.blocks.first else {
            Issue.record("Expected energy details list")
            return
        }
        #expect(list.common.id == "energy.details")
        #expect(list.collapsed)
        #expect(list.rows.map(\.valueText) == ["64", "58"])
        #expect(ScreenBlockPresentation.listDisclosureTitle(list) == "Daily energy snapshots")
    }

    @Test(arguments: ["false", #""true""#, "null", "1", nil] as [String?])
    func listsWithoutBooleanTrueRemainPlain(_ value: String?) throws {
        let flag = value.map { #""collapsed":\#($0),"# } ?? ""
        let screen = try response(blocks: #"[{"id":"l","type":"list","title":"Details","list":{\#(flag)"rows":[{"title":"Snapshot"}]}}]"#)
        guard case .list(let list) = screen.blocks.first else {
            Issue.record("Expected list to retain its rows")
            return
        }
        #expect(!list.collapsed)
        #expect(list.rows.map(\.title) == ["Snapshot"])
        #expect(ScreenBlockPresentation.listDisclosureTitle(list) == nil)
    }

    // MARK: Request

    @Test func activitySessionsRespectCatalogAndFocus() throws {
        func decoded(_ catalog: Int, _ section: String = "activity") throws -> ScreenResponse {
            let json = """
            {"key":"section","enabled":true,"catalog":\(catalog),"params":{"section":"\(section)"},"blocks":[],
             "workouts":{"title":"Workouts","empty":"None","sessions":[
                {"id":"a","date":"2026-01-01","time":"10:00","sport":"Tennis","duration":"40 min"},
                {"id":"b","date":"2026-01-01","time":"08:00","sport":"Tennis","duration":"30 min"}]}}
            """
            return try JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8))
        }
        let feed = try #require(decoded(5).workouts)
        #expect(feed.focused("b").map(\.id) == ["b", "a"])
        #expect(feed.focused("unknown") == feed.sessions)
        #expect(try decoded(4).workouts == nil)
        #expect(try decoded(5, "recovery").workouts == nil)
    }

    @Test func screenQueryIsSortedAndAlwaysAsksForCatalog5() {
        let items = ServerClient.screenQuery(params: ["section": "recovery", "days": "30", "lang": "xx", "catalog": "9"], lang: "ru")
        #expect(items.map(\.name) == ["lang", "catalog", "days", "section"])
        #expect(items.map(\.value) == ["ru", "5", "30", "recovery"])
        #expect(ServerClient.screenQuery(params: [:], lang: "en").map(\.name) == ["lang", "catalog"])
        var comps = URLComponents(string: "https://h.example/api/screens/section")!
        comps.queryItems = ServerClient.screenQuery(params: ["x": "a b&c"], lang: "ru")
        #expect(comps.percentEncodedQuery == "lang=ru&catalog=5&x=a%20b%26c")
    }

    // MARK: Lenient optional fields

    @Test func aBadOptionalFieldNeverDropsItsElement() throws {
        let r = try response(blocks: #"""
        [{"id":"v","type":"value_cards","value_cards":{"items":[
           {"title":"A","value_text":"1","tone":5,"trend":["up"],"navigation":"x","action":7}]}},
         {"id":"l","type":"list","list":{"rows":[{"title":"R","tone":false,"navigation":3}]}},
         {"id":"c","type":"chart_line","chart_line":{"unit":"bpm","area":"yes","compact":1,"stacked":"no","axis":4,"band":"b",
           "caption":9,"series":[{"id":"a","label":"A","color_token":7}],
           "points":[{"date":"2026-12-10","text":3,"values":{"a":1}}]}},
         {"id":"s","type":"stat","stat":{"value_text":"1","label":"L","caption":2,"badge":"x","as_of":4}},
         {"id":"k","type":"callout","callout":{"title":"T","body":1,"tone":2,"note":3,"badge":{"text":5},"lines":"x"}},
         {"id":"g","type":"tile_grid","tile_grid":{"tiles":[{"id":"t","title":"T","value_text":"1","icon":1,"tone":2,
           "state_text":3,"range":"r","range_text":4,"note":5,"as_of":6,"navigation":7,"action":8}]}},
         {"id":"r","type":"ring_row","ring_row":{"items":[{"id":"a","title":"A","value_text":"1","fraction":"x","tone":1,"caption":2}]}}]
        """#)
        #expect(r.renderableBlocks.count == 7)
        guard case .valueCards(let cards) = r.blocks[0] else { Issue.record("card dropped"); return }
        #expect(cards.items.count == 1 && cards.items[0].tone == nil && cards.items[0].trend == nil && cards.items[0].navigation == nil)
        guard case .chartLine(let chart) = r.blocks[2] else { Issue.record("chart dropped"); return }
        #expect(!chart.area && !chart.compact && chart.axis == nil && chart.band == nil && chart.caption == nil)
        #expect(chart.series[0].colorToken == nil && chart.points[0].values == ["a": 1] && chart.points[0].text == nil)
        guard case .tileGrid(let grid) = r.blocks[5] else { Issue.record("tiles dropped"); return }
        #expect(grid.tiles.count == 1 && grid.tiles[0].icon == nil && grid.tiles[0].range == nil && grid.tiles[0].navigation == nil)
        guard case .ringRow(let ring) = r.blocks[6] else { Issue.record("rings dropped"); return }
        #expect(ring.items[0].fraction == nil && ring.items[0].tone == .neutral)
    }

    @Test func collectionsKeepValidSiblingsInWireOrder() throws {
        let r = try response(blocks: #"""
        [{"id":"c","type":"chart_bar","chart_bar":{"unit":"kcal",
           "series":[{"id":"a","label":"A"},5,{"id":"b","label":"B"}],
           "points":[{"date":"2026-12-10","values":{"a":1,"b":"x","c":null}},"junk",{"date":"2026-12-11","values":{"b":2}}]}},
         {"id":"t","type":"text","text":{"paragraphs":["one",2,"  ","three"]}},
         {"id":"k","type":"callout","callout":{"title":"T","lines":["l1",null,"l2",3]}}]
        """#)
        guard case .chartBar(let chart) = r.blocks[0], case .text(let text) = r.blocks[1], case .callout(let callout) = r.blocks[2] else {
            Issue.record("blocks dropped"); return
        }
        #expect(chart.series.map(\.id) == ["a", "b"])
        #expect(chart.points.map(\.date) == ["2026-12-10", "2026-12-11"])
        #expect(chart.points[0].values == ["a": 1] && chart.points[1].values == ["b": 2])
        #expect(text.paragraphs == ["one", "three"])
        #expect(callout.lines == ["l1", "l2"])
    }

    @Test func navigationParamsOfTheWrongTypeDropOnlyTheNavigation() throws {
        let r = try response(blocks: #"""
        [{"id":"c","type":"callout","callout":{"title":"T","navigation":{"kind":"open_screen","label":"L","screen":"trends","params":{"days":7}}}}]
        """#)
        guard case .callout(let c) = r.blocks[0] else { Issue.record("callout dropped"); return }
        #expect(c.navigation == nil)
        let echoed = try response(blocks: "[]", extra: #","params":{"days":"7","bad":3}"#)
        #expect(echoed.params == ["days": "7"])
    }

    // MARK: Round 2: common and v1 fields, null

    @Test func mistypedCommonAndV1OptionalsKeepTheBlock() throws {
        let r = try response(blocks: #"""
        [{"id":"l","type":"list","title":5,"as_of":3,"state":1,"action":9,"navigation":"x","list":{"rows":[{"title":"A"}]}},
         {"id":"r","type":"ring","ring":{"value_text":"1","caption":"c","fraction":"0.5","tone":3,"accessibility_label":4}},
         {"id":"b","type":"breakdown","breakdown":{"note":7,"segments":[{"stage":"deep","label":"D","value_text":"1h","value":60},
            {"stage":"core","label":"C","value_text":"2h","value":"x"}]}},
         {"id":"s","type":"chart_stacked","chart_stacked":{"unit":"hours","caption":1,"accessibility_label":2,
            "series":[{"stage":"deep","label":"D"},{"stage":"rem","label":"R"}],
            "points":[{"date":"2026-12-10","text":5,"values":{"deep":1,"rem":"bad"}}]}}]
        """#)
        #expect(r.renderableBlocks.map(\.id) == ["l", "r", "b", "s"])
        guard case .list(let list) = r.blocks[0], case .ring(let ring) = r.blocks[1],
              case .breakdown(let breakdown) = r.blocks[2], case .chartStacked(let chart) = r.blocks[3] else { Issue.record("dropped"); return }
        #expect(list.common.title == nil && list.common.asOf == nil && list.common.state == .ready && list.common.action == nil)
        #expect(ring.fraction == nil && ring.tone == .neutral && ring.accessibilityLabel == nil)
        #expect(breakdown.segments.map(\.stage) == ["deep"] && breakdown.note == nil)
        #expect(chart.points.count == 1 && chart.points[0].values == ["deep": 1] && chart.points[0].text == nil && chart.caption == nil)
    }

    @Test func explicitNullIsTheSameAsAbsent() throws {
        #expect(try navigation(#"{"kind":"open_metric","label":"L","metric":"resting_heart_rate","monitor":null}"#)?.target
                == .metric(key: "resting_heart_rate", monitor: nil))
        let n = try navigation(#"{"kind":"open_metric","label":"L","metric":"resting_heart_rate","params":null,"monitor":{"key":"resting_hr","band":null,"title":null}}"#)
        guard case .metric(_, let monitor) = try #require(n).target else { Issue.record("not a metric"); return }
        #expect(monitor?.key == "resting_hr" && monitor?.band == nil && monitor?.title == nil)
        // wrist_temp with band:null is valid (no band).
        #expect(try navigation(#"{"kind":"open_metric","label":"L","metric":"wrist_temperature","monitor":{"key":"wrist_temp","band":null}}"#) != nil)
        #expect(try navigation(#"{"kind":"open_screen","label":"L","screen":"sleep","params":null,"metric":null,"monitor":null}"#) != nil)
        let r = try response(blocks: #"[{"id":"c","type":"callout","navigation":null,"action":null,"callout":{"title":"T","navigation":null}}]"#)
        #expect(r.renderableBlocks.count == 1)
    }
}
