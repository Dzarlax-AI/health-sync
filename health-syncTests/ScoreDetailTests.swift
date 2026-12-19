import Foundation
import Testing
@testable import health_sync

@MainActor struct ScoreDetailTests {
    @Test func timelineGapsAndMissingData() {
        let day = ScoreDetail.Day(date: "2026-01-01", label: "Day", points: [
            .init(time: "08:15", value: 67), .init(time: "09:45", value: 0),
            .init(time: "11:16", value: 42), .init(time: "11:16", value: 74),
            .init(time: "11:30", value: 150), .init(time: "25:99", value: 20)
        ])
        #expect(day.marks.map(\.minute) == [495, 585, 676])
        #expect(day.marks.map(\.segment) == [0, 0, 1])
    }

    @Test func catalogScope() {
        #expect(ServerClient.screenCatalog(for: "energy") == 9)
        #expect(ServerClient.screenCatalog(for: "section", params: ["section": "recovery"]) == 8)
        #expect(ServerClient.screenCatalog(for: "section", params: ["section": "activity"]) == 9)
        #expect(ServerClient.screenCatalog(for: "section", params: ["section": "cardio"]) == 9)
        #expect(ServerClient.screenCatalog(for: "sleep") == 9)
        #expect(ServerClient.screenCatalog(for: "section", params: ["section": "other"]) == 5)
    }

    @Test func acceptsOnlyMatchingExplanations() throws {
        let json = """
        {"catalog":8,"enabled":true,"lang":"en","date":"2026-01-01","key":"energy",
         "hero":{"id":"energy.hero","type":"ring","as_of":"2026-01-01","ring":{"value_text":"61","caption":"Now","fraction":0.61}},
         "blocks":[{"id":"energy.verdict","type":"callout","callout":{"title":"Message","body":"Guidance"}}],
         "timeline":[{"date":"2026-01-01","label":"Today","points":[{"time":"08:09","value":61}]}],
         "explanation":{"key":"energy","lang":"en","date":"2026-01-01","value":{"text":"61"},
          "blocks":[{"type":"contributions","id":"energy.balance","items":[{"value":0,"text":"0"}]},
                    {"type":"contributions","id":"energy.drain","items":[{"text":"Pending"}]}]}}
        """
        func decode(_ data: String) throws -> ScreenResponse {
            try JSONDecoder().decode(ScreenResponse.self, from: Data(data.utf8))
        }
        let response = try decode(json)
        let upgraded = try decode(json.replacingOccurrences(of: "catalog\":8", with: "catalog\":9"))
        #expect(upgraded.explanation == response.explanation)
        #expect(upgraded.timeline == response.timeline)
        #expect(ScreenBlockPresentation.energyVerdict(response)?.body == "Guidance")
        #expect(ScreenBlockPresentation.renderedIDs(response) == ["energy.hero"])
        let rich = try decode(json.replacingOccurrences(of: #""title":"Message""#, with: #""title":"Message","lines":["Keep"]"#))
        #expect(ScreenBlockPresentation.renderedIDs(rich) == ["energy.hero", "energy.verdict"])
        #expect(response.explanation?.scoreFactors.first?.id == "energy.drain")
        #expect(response.explanation?.scoreFactors.first?.items.first?.value == nil)
        #expect(response.timeline?.first?.marks.first?.minute == 489)
        for (old, new) in [("catalog\":8", "catalog\":5"), ("value_text\":\"61", "value_text\":\"62"),
                           ("as_of\":\"2026", "as_of\":\"2025"), ("enabled\":true", "enabled\":false")] {
            let fallback = try decode(json.replacingOccurrences(of: old, with: new))
            #expect(fallback.explanation == nil)
            #expect(fallback.timeline == nil)
            #expect(fallback.hasRenderableHero)
            #expect(ScreenBlockPresentation.renderedIDs(fallback) == ["energy.hero", "energy.verdict"])
        }
        let older = try decode(json.replacingOccurrences(of: "energy.drain", with: "unknown"))
        #expect(older.explanation?.scoreFactors.first?.id == "energy.balance")
    }

    @Test func pendingActivityUsesExplanationText() {
        let detail = ExplanationResponse(key: "energy", blocks: [
            ExplanationBlock(kind: .text, text: "Pending", id: "energy.drain")
        ])
        #expect(detail.scoreFactors.first?.text == "Pending")
    }

    @Test func previousFollowsBaselineEvenIfSuppliedFirst() throws {
        let json = """
        {"key":"readiness","blocks":[{"id":"readiness.previous","type":"text","text":"No changes","tab_label":"Yesterday"},
           {"id":"readiness.baseline","type":"changes","subtitle":"Usual","items":[{"value":-1,"text":"-1"}]}]}
        """
        let explanation = try JSONDecoder().decode(ExplanationResponse.self, from: Data(json.utf8))
        #expect(explanation.scoreFactors.first?.subtitle == "Usual")
        #expect(explanation.scoreFactors.last?.tabLabel == "Yesterday")
    }

    @Test func panelsRequireCorrectScreenLanguageAndNight() throws {
        let json = """
        {"catalog":9,"enabled":true,"lang":"en","date":"2026-01-01","key":"sleep",
         "hero":{"id":"sleep.hero","type":"ring","as_of":"2026-01-01","ring":{"value_text":"7 h","caption":"Sleep"}},
         "blocks":[],"panels":[false,null,
           {"key":"sleep_duration","title":"Duration","date":"2026-01-01","lang":"en","value":{"text":"7 h"},
            "blocks":[{"type":"summary","text":"Usual"}]},
           {"key":"sleep_need","title":"Need","date":"2025-12-31","lang":"en","value":{"text":"8 h"},
            "blocks":[{"type":"summary","text":"Goal"}]},
           {"key":"sleep_score","title":"Score","date":"2026-01-01","lang":"sr","value":{"text":"77"},
            "blocks":[{"type":"summary","text":"Score"}]}]}
        """
        func decode(_ input: String) throws -> ScreenResponse {
            try JSONDecoder().decode(ScreenResponse.self, from: Data(input.utf8))
        }
        let response = try decode(json)
        #expect(response.panels.map(\.key) == ["sleep_duration"])
        #expect(response.sleepDurationRing?.valueText == "7 h")
        // The duration panel becomes the header, so it is not repeated as a card.
        #expect(response.sleepHeaderPanel?.key == "sleep_duration")
        #expect(response.cardPanels.isEmpty)
        for (old, new) in [("catalog\":9", "catalog\":8"), ("enabled\":true", "enabled\":false"),
                           ("sleep_duration", "stress"), ("as_of\":\"2026", "as_of\":\"2025")] {
            let fallback = try decode(json.replacingOccurrences(of: old, with: new))
            #expect(fallback.panels.isEmpty)
            #expect(fallback.hasRenderableHero)
        }
    }

    @Test func independentCardioDateAndNoCrossSectionPanels() throws {
        let json = """
        {"catalog":9,"enabled":true,"lang":"en","key":"section","date":"2026-01-01","params":{"section":"cardio"},
        "blocks":[],"panels":[{"key":"cardio","title":"Cardio","date":"2025-12-18","lang":"en",
         "blocks":[{"type":"summary","text":"Last reading"}]}]}
        """
        let screen = try JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8))
        #expect(screen.panels.first?.date == "2025-12-18")
        let activity = json.replacingOccurrences(of: "section\":\"cardio", with: "section\":\"activity")
        #expect(try JSONDecoder().decode(ScreenResponse.self, from: Data(activity.utf8)).panels.isEmpty)
    }

    @Test func rejectedPanelsAreAFailureAndNoPanelsAreEmpty() throws {
        func outcome(_ panels: String) throws -> ScreenOutcome {
            let json = """
            {"catalog":9,"enabled":true,"lang":"en","key":"section","date":"2026-01-01","params":{"section":"cardio"},
            "blocks":[],"panels":\(panels)}
            """
            return .classify(try JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8)), expectedKey: "section")
        }
        let panel = #"[{"key":"cardio","title":"Cardio","date":"2025-12-18","lang":"LANG","blocks":[{"type":"summary","text":"Last"}]}]"#
        #expect(try outcome(panel.replacingOccurrences(of: "LANG", with: "sr")) == .failed)
        if case .success = try outcome(panel.replacingOccurrences(of: "LANG", with: "en")) {} else { Issue.record("valid panel") }
        for empty in ["[]", "null"] {
            if case .empty = try outcome(empty) {} else { Issue.record("empty panels") }
        }
    }

    @Test func energyPanelsKeepThePreliminaryStateOfTheirTiles() throws {
        func screen(group: String, item: String, secondIcon: String = "waveform") throws -> ScreenResponse {
            let json = """
            {"catalog":9,"enabled":true,"lang":"en","key":"energy","date":"2026-01-01",
             "hero":{"id":"energy.hero","type":"ring","as_of":"2026-01-01","ring":{"value_text":"60","caption":"Energy"}},
             "blocks":[{"id":"energy.load","type":"value_cards","as_of":"2026-01-01","state":"\(group)","value_cards":{"items":[
               {"title":"Load","value_text":"40","icon":"activity","state":"\(item)"},
               {"title":"Stress","value_text":"20","icon":"\(secondIcon)"}]}}],
             "panels":[
               {"key":"strain","title":"Load","date":"2026-01-01","lang":"en","value":{"text":"40"},"blocks":[{"type":"summary","text":"L"}]},
               {"key":"stress","title":"Stress","date":"2026-01-01","lang":"en","value":{"text":"20"},"blocks":[{"type":"summary","text":"S"}]}]}
            """
            return try JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8))
        }
        let ready = try screen(group: "ready", item: "ready")
        #expect(ready.renderableBlocks.first.map(ready.panelReplaces) == true)
        #expect(ready.panelState("strain") == .ready && ready.panelState("stress") == .ready)
        let item = try screen(group: "ready", item: "preliminary")
        #expect(item.panelState("strain") == .preliminary && item.panelState("stress") == .ready)
        #expect(try screen(group: "preliminary", item: "ready").panelState("stress") == .preliminary)
        // Two tiles of one kind stay as they are.
        let repeated = try screen(group: "ready", item: "ready", secondIcon: "activity")
        #expect(repeated.renderableBlocks.first.map(repeated.panelReplaces) == false)
    }

    @Test func workoutSelectionAndMissingFocus() throws {
        let json = """
        {"title":"Workouts","empty":"None","sessions":[
         {"id":"recent","sport":"Run","duration":"25 min","date":"2026-01-02","time":"10:00"},
         {"id":"earlier","sport":"Walk","duration":"40 min","date":"2026-01-01","time":"11:00"}]}
        """
        let feed = try JSONDecoder().decode(WorkoutFeed.self, from: Data(json.utf8))
        #expect(feed.initialSelection(nil) == "recent")
        #expect(feed.initialSelection("unknown") == "recent")
        #expect(feed.initialSelection("earlier") == "earlier")
        #expect(feed.focused("earlier").map(\.id) == ["earlier", "recent"])
        #expect(WorkoutFeed(title: "", empty: "None", sessions: []).initialSelection(nil) == nil)
    }

    @Test func workoutRefreshKeepsTheUsersChoice() {
        func feed(_ ids: [String]) -> WorkoutFeed {
            WorkoutFeed(title: "", empty: "", sessions: ids.map {
                .init(id: $0, date: "2026-01-02", time: "", sport: "", duration: "", metrics: nil,
                      zones: nil, comparison: nil, analysis: nil)
            })
        }
        let refreshed = feed(["c", "a", "b"])
        // The user reopened the old first session: the arriving target must not take over.
        #expect(refreshed.selectionAfterRefresh("a", previousFirst: "a", target: "b", userChose: true) == "a")
        #expect(refreshed.selectionAfterRefresh(nil, previousFirst: "a", target: "b", userChose: true) == nil)
        #expect(refreshed.selectionAfterRefresh("a", previousFirst: "a", target: "b", userChose: false) == "b")
        #expect(refreshed.selectionAfterRefresh("a", previousFirst: "a", target: nil, userChose: false) == "c")
        #expect(refreshed.selectionAfterRefresh("gone", previousFirst: "a", target: nil, userChose: true) == "c")
    }

    @Test func preliminaryOrDatedVerdictIsNotPromoted() throws {
        let json = """
        {"catalog":9,"enabled":true,"lang":"en","date":"2026-01-01","key":"energy",
         "hero":{"id":"energy.hero","type":"ring","as_of":"2026-01-01","state":"preliminary","ring":{"value_text":"61","caption":"Now","fraction":0.61}},
         "labels":{"preliminary":"Preliminary"},
         "blocks":[{"id":"energy.verdict","type":"callout","callout":{"title":"Message","body":"Guidance"}}],
         "explanation":{"key":"energy","lang":"en","date":"2026-01-01","value":{"text":"61"},
          "blocks":[{"type":"contributions","id":"energy.balance","items":[{"value":0,"text":"0"}]}]}}
        """
        func decode(_ input: String) throws -> ScreenResponse {
            try JSONDecoder().decode(ScreenResponse.self, from: Data(input.utf8))
        }
        let plain = try decode(json)
        #expect(ScreenBlockPresentation.energyVerdict(plain)?.body == "Guidance")
        guard case .ring(let ring) = plain.hero else { Issue.record("no ring"); return }
        #expect(ScreenBlockPresentation.preliminaryText(state: ring.common.state, labels: plain.labels) == "Preliminary")
        let prelim = try decode(json.replacingOccurrences(of: #""id":"energy.verdict","type":"callout""#,
                                                         with: #""id":"energy.verdict","type":"callout","state":"preliminary""#))
        #expect(ScreenBlockPresentation.energyVerdict(prelim) == nil)
        #expect(ScreenBlockPresentation.renderedIDs(prelim) == ["energy.hero", "energy.verdict"])
        let dated = try decode(json.replacingOccurrences(of: #""id":"energy.verdict","type":"callout""#,
                                                        with: #""id":"energy.verdict","type":"callout","as_of":"2025-12-31""#))
        #expect(ScreenBlockPresentation.energyVerdict(dated) == nil)
    }

    @Test func sleepHeroStaysWhenPanelCannotShowIt() throws {
        func decode(_ hero: String, _ panelValue: String) throws -> ScreenResponse {
            let json = """
            {"catalog":9,"enabled":true,"lang":"en","date":"2026-01-01","key":"sleep",
             "hero":{"id":"sleep.hero","type":"ring","as_of":"2026-01-01","ring":{\(hero)}},
             "blocks":[],"panels":[{"key":"sleep_duration","title":"Duration","date":"2026-01-01","lang":"en",\(panelValue)
              "blocks":[{"type":"summary","text":"Usual"}]}]}
            """
            return try JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8))
        }
        #expect(try decode(#""value_text":"7 h","caption":"Sleep""#, "").sleepDurationRing == nil)
        #expect(try decode(#""value_text":"7 h","caption":"Sleep""#, #""value":{"text":"7 h"},"#).sleepDurationRing != nil)
        #expect(try decode(#""value_text":"7 h","caption":"Sleep","fraction":0.9"#, "").sleepDurationRing != nil)
    }

    @Test func sleepHeaderShowsTheQualityOfTheSameNight() throws {
        func decode(date: String = "2026-01-01", score: String = "84") throws -> ScreenResponse {
            let json = """
            {"catalog":9,"enabled":true,"lang":"en","date":"2026-01-01","key":"sleep",
             "hero":{"id":"sleep.hero","type":"ring","as_of":"2026-01-01","ring":{"value_text":"7 h","caption":"Usual","fraction":0.9}},
             "blocks":[],"panels":[
              {"key":"sleep_duration","title":"Duration","date":"2026-01-01","lang":"en","value":{"text":"7 h"},
               "blocks":[{"type":"summary","text":"Usual"}]},
              {"key":"sleep_score","title":"Quality","date":"\(date)","lang":"en","value":{"text":"\(score)"},
               "blocks":[{"type":"summary","text":"Restful"}]}]}
            """
            return try JSONDecoder().decode(ScreenResponse.self, from: Data(json.utf8))
        }
        let quality = try decode()
        #expect(quality.sleepQualityRing?.valueText == "84" && quality.sleepQualityRing?.fraction == 0.84)
        #expect(quality.sleepHeaderPanel?.key == "sleep_score")
        #expect(quality.cardPanels.map(\.key) == ["sleep_duration"])
        for other in [try decode(date: "2025-12-31"), try decode(score: "—")] {
            #expect(other.sleepQualityRing == nil)
            #expect(other.sleepHeaderPanel?.key == "sleep_duration")
        }
    }

    @Test func feedKnowsWhenTargetArrives() {
        let early = WorkoutFeed(title: "", empty: "", sessions: [])
        #expect(!early.contains("later"))
        #expect(!early.contains(nil))
    }
}
