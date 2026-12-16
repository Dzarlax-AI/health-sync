import Foundation
import SwiftUI
import Testing
@testable import health_sync

/// Fixtures mirror the output shape of the backend presenters in
/// health_dashboard#339 (`internal/explain`): readiness (en) and sleep_duration (ru).
private enum ExplanationFixtures {
    static let readiness = #"""
    {"key":"readiness","date":"2026-12-05","rule_version":"readiness-explanation-v1","lang":"en",
     "title":"Readiness 72","value":{"text":"72","band":"fair"},"status":"calculated",
     "blocks":[
      {"type":"equation","terms":[
        {"label":"Base","text":"60"},
        {"label":"HRV","text":"+8.4","tone":"positive"},
        {"label":"Resting HR","text":"-2.1","tone":"negative"},
        {"label":"Sleep","text":"+6.0","tone":"positive"},
        {"label":"Limit: short sleep","text":"80 → 72","tone":"warning"},
        {"label":"Result","text":"72","result":true}]},
      {"type":"contributions","title":"Components","scale":25,"items":[
        {"label":"HRV","text":"+8.4","value":8.4,"tone":"positive","detail":"z +1.2"},
        {"label":"Resting HR","text":"-2.1","value":-2.1,"tone":"negative","detail":"z -0.4"},
        {"label":"Sleep","text":"+6.0","value":6.0,"tone":"positive","detail":"z +0.9"}]},
      {"type":"notes","title":"Limits","tone":"warning","items":[
        {"text":"Limit: short sleep (80 → 72)","tone":"warning"},
        {"text":"Not enough history for a baseline comparison.","tone":"info"}]},
      {"type":"changes","title":"Yesterday 68 → today 72","items":[
        {"label":"HRV","text":"+3.2","value":3.2,"tone":"positive"},
        {"label":"Sleep","text":"-1.0","value":-1.0,"tone":"negative","detail":"Absent today"}]},
      {"type":"text","title":"Baseline","text":"Nothing changed."},
      {"type":"facts","items":[
        {"label":"HRV baseline","text":"48.0 ± 6.2 over 28 days"},
        {"label":"Confidence","text":"Medium"}]}
     ]}
    """#

    static let sleepRu = #"""
    {"key":"sleep_duration","date":"2026-12-05","rule_version":"sleep-duration-comparison-v1","lang":"ru",
     "title":"Длительность сна","value":{"text":"7 ч 05 мин"},"status":"available",
     "blocks":[
      {"type":"changes","items":[{"label":"Относительно обычного","text":"+25 мин","value":25,"tone":"positive"}]},
      {"type":"facts","items":[
        {"label":"Сон","text":"7 ч 05 мин"},
        {"label":"Обычно","text":"6 ч 40 мин"},
        {"label":"Ночей","text":"21"},
        {"label":"Окно","text":"2026-11-05 — 2026-12-05"}]},
      {"type":"notes","items":[{"text":"Предварительные данные.","tone":"info"}]}
     ]}
    """#

    @MainActor static func decode(_ json: String) throws -> ExplanationResponse {
        try JSONDecoder().decode(ExplanationResponse.self, from: Data(json.utf8))
    }
}

@MainActor
struct ExplanationTests {
    @Test
    func decodesReadinessFixture() throws {
        let r = try ExplanationFixtures.decode(ExplanationFixtures.readiness)
        #expect(r.key == "readiness")
        #expect(r.ruleVersion == "readiness-explanation-v1")
        #expect(r.value?.text == "72")
        #expect(r.value?.band == "fair")
        #expect(r.blocks.map(\.kind) == [.equation, .contributions, .notes, .changes, .text, .facts])
        let eq = r.blocks[0]
        #expect(eq.terms.count == 6)
        #expect(eq.terms.last?.isResult == true)
        #expect(eq.terms[4].tone == .warning)
        let contrib = r.blocks[1]
        #expect(contrib.scale == 25)
        #expect(contrib.items[1].value == -2.1)
        #expect(contrib.items[1].tone == .negative)
        #expect(r.blocks[2].tone == .warning)
        #expect(r.blocks[2].items[1].tone == .info)
        #expect(r.blocks[4].text == "Nothing changed.")
    }

    @Test
    func decodesSleepFixture() throws {
        let r = try ExplanationFixtures.decode(ExplanationFixtures.sleepRu)
        #expect(r.key == "sleep_duration")
        #expect(r.lang == "ru")
        #expect(r.value?.band == nil)
        #expect(r.blocks.map(\.kind) == [.changes, .facts, .notes])
        #expect(r.blocks[0].items[0].value == 25)
        #expect(r.blocks[1].items.count == 4)
    }

    @Test
    func unknownBlockTypeIsSkippedAndOthersRemain() throws {
        let r = try ExplanationFixtures.decode(#"""
        {"title":"T","blocks":[
          {"type":"text","text":"a"},
          {"type":"heatmap","title":"future","items":[{"text":"x"}],"brand_new_field":{"a":1}},
          {"type":"facts","items":[{"label":"k","text":"v","extra":true}]},
          42,
          {"type":null},
          {"type":"notes","items":[{"text":"n"}]}
        ]}
        """#)
        #expect(r.blocks.map(\.kind) == [.text, .facts, .notes])
    }

    @Test
    func nullAndMissingFieldsDoNotFailDecoding() throws {
        let r = try ExplanationFixtures.decode(#"""
        {"key":null,"date":null,"rule_version":null,"lang":null,"title":null,"value":null,"status":null,
         "blocks":[
          {"type":"equation","terms":null,"title":null,"tone":null,"scale":null},
          {"type":"contributions","scale":null,"items":[{"label":null,"text":null,"value":null,"detail":null,"tone":null}]},
          {"type":"text","text":null},
          {"type":"changes"}
        ]}
        """#)
        #expect(r.title == "")
        #expect(r.value == nil)
        #expect(r.blocks.count == 4)
        #expect(r.blocks[0].terms.isEmpty)
        #expect(r.blocks[1].items.count == 1)
        #expect(r.blocks[1].items[0].text == "")
        #expect(r.blocks[1].items[0].value == nil)
        #expect(r.blocks[3].items.isEmpty)

        let empty = try ExplanationFixtures.decode("{}")
        #expect(empty.blocks.isEmpty)
        let wrongTypes = try ExplanationFixtures.decode(#"{"title":5,"blocks":"nope","value":"x"}"#)
        #expect(wrongTypes.blocks.isEmpty)
    }

    @Test
    func unknownToneFallsBackToNeutral() throws {
        let r = try ExplanationFixtures.decode(#"""
        {"blocks":[{"type":"notes","tone":"sparkly","items":[{"text":"a","tone":"critical"},{"text":"b","tone":"INFO"}]}]}
        """#)
        #expect(r.blocks[0].tone == .neutral)
        #expect(r.blocks[0].items.map(\.tone) == [.neutral, .neutral])
        #expect(ExplanationTone(raw: nil) == .neutral)
        for (raw, tone) in [("positive", ExplanationTone.positive), ("negative", .negative),
                            ("neutral", .neutral), ("warning", .warning), ("info", .info)] {
            #expect(ExplanationTone(raw: raw) == tone)
        }
    }

    @Test
    func briefingAndSleepComparisonCarryOptionalKeys() throws {
        let with = try JSONDecoder().decode(BriefingResponse.self,
            from: Data(#"{"date":"2026-12-05","readiness_explanation_key":"readiness"}"#.utf8))
        #expect(with.readinessExplanationKey == "readiness")
        let without = try JSONDecoder().decode(BriefingResponse.self, from: Data(#"{"date":"2026-12-05"}"#.utf8))
        #expect(without.readinessExplanationKey == nil)
        let nulled = try JSONDecoder().decode(BriefingResponse.self,
            from: Data(#"{"date":"2026-12-05","readiness_explanation_key":null}"#.utf8))
        #expect(nulled.readinessExplanationKey == nil)

        let cmp = try JSONDecoder().decode(SleepComparisonResponse.self,
            from: Data(#"{"wake_date":"2026-12-05","status":"available","explanation_key":"sleep_duration","delta_minutes":null}"#.utf8))
        #expect(cmp.explanationKey == "sleep_duration")
        let none = try JSONDecoder().decode(SleepComparisonResponse.self, from: Data(#"{"status":"no_night"}"#.utf8))
        #expect(none.explanationKey == nil)
        let blank = try JSONDecoder().decode(SleepComparisonResponse.self, from: Data(#"{"explanation_key":""}"#.utf8))
        #expect(blank.explanationKey == nil)
    }

    @Test
    func briefingCarriesEnergyAndSleepScoreKeys() throws {
        let with = try JSONDecoder().decode(BriefingResponse.self, from: Data(#"""
        {"date":"2026-12-05",
         "energy_bank":{"capacity":85,"current":58,"drain_so_far":27,"strain":12,"stress":8,
                        "action_verdict":"moderate","verdict_reason":"x","explanation_key":"energy"},
         "sleep_quality":{"explanation_key":"sleep_score","score_pct":81}}
        """#.utf8))
        #expect(with.energyBank?.explanationKey == "energy")
        #expect(with.energyExplanationKey == "energy")
        #expect(with.sleepQuality?.explanationKey == "sleep_score")
        #expect(with.sleepScoreExplanationKey == "sleep_score")
        #expect(with.sleepQuality?.scorePct == 81)
        // Only the briefing's own night is explainable.
        #expect(with.sleepScoreExplanationKey(forNight: "2026-12-05") == "sleep_score")
        #expect(with.sleepScoreExplanationKey(forNight: "2026-12-04") == nil)

        // Older server: the fields are absent and the entry points hide.
        let without = try JSONDecoder().decode(BriefingResponse.self, from: Data(#"""
        {"date":"2026-12-05",
         "energy_bank":{"capacity":85,"current":58,"drain_so_far":27,"strain":12,"stress":8,
                        "action_verdict":"moderate","verdict_reason":"x"}}
        """#.utf8))
        #expect(without.energyBank != nil)
        #expect(without.energyExplanationKey == nil)
        #expect(without.sleepQuality == nil)
        #expect(without.sleepScoreExplanationKey == nil)
        #expect(without.sleepScoreExplanationKey(forNight: "2026-12-05") == nil)

        // Null, blank and a malformed object never fail the briefing.
        let odd = try JSONDecoder().decode(BriefingResponse.self, from: Data(#"""
        {"date":"2026-12-05",
         "energy_bank":{"capacity":85,"current":58,"drain_so_far":27,"strain":12,"stress":8,
                        "action_verdict":"moderate","verdict_reason":"x","explanation_key":" "},
         "sleep_quality":"nope"}
        """#.utf8))
        #expect(odd.energyExplanationKey == nil)
        #expect(odd.sleepScoreExplanationKey == nil)
        let nulled = try JSONDecoder().decode(BriefingResponse.self,
            from: Data(#"{"date":"2026-12-05","sleep_quality":{"explanation_key":null}}"#.utf8))
        #expect(nulled.sleepScoreExplanationKey == nil)
        #expect(nulled.sleepQuality?.scorePct == nil)
    }

    @Test
    func contributionItemLinksOnlyWithKey() throws {
        let r = try ExplanationFixtures.decode(#"""
        {"blocks":[{"type":"contributions","items":[
          {"label":"HRV","text":"+8.4","explanation_key":"hrv"},
          {"label":"Resting HR","text":"-2.1","explanation_key":"resting_hr"},
          {"label":"Sleep","text":"+6.0"},
          {"label":"Blank","text":"0","explanation_key":""},
          {"label":"Null","text":"0","explanation_key":null}]}]}
        """#)
        #expect(r.blocks[0].items.map(\.explanationKey) == ["hrv", "resting_hr", nil, nil, nil])
        // The row renders in both shapes.
        _ = ExplanationBlockView(block: r.blocks[0]).body
        // Rows from older servers decode exactly as before.
        let legacy = try ExplanationFixtures.decode(ExplanationFixtures.readiness)
        #expect(legacy.blocks.flatMap(\.items).allSatisfy { $0.explanationKey == nil })
    }

    @Test
    func barGeometryClampsToScale() {
        #expect(ExplanationBarGeometry.fraction(value: 12.5, scale: 25) == 0.5)
        #expect(ExplanationBarGeometry.fraction(value: -50, scale: 25) == -1)
        #expect(ExplanationBarGeometry.fraction(value: 5, scale: nil) == 0)
        #expect(ExplanationBarGeometry.fraction(value: 5, scale: 0) == 0)
        #expect(ExplanationBarGeometry.fraction(value: nil, scale: 25) == 0)
    }

    @Test
    func rendererBuildsForEveryBlockType() throws {
        for json in [ExplanationFixtures.readiness, ExplanationFixtures.sleepRu] {
            let r = try ExplanationFixtures.decode(json)
            _ = ExplanationBlocksView(blocks: r.blocks).body
            for block in r.blocks { _ = ExplanationBlockView(block: block).body }
        }
        // Skipped and empty blocks must build too.
        let odd: [ExplanationBlock] = [
            ExplanationBlock(kind: .unknown("future")),
            ExplanationBlock(kind: .equation), ExplanationBlock(kind: .contributions),
            ExplanationBlock(kind: .changes), ExplanationBlock(kind: .facts),
            ExplanationBlock(kind: .notes), ExplanationBlock(kind: .text),
        ]
        _ = ExplanationBlocksView(blocks: odd).body
        for block in odd { _ = ExplanationBlockView(block: block).body }
        _ = ExplanationWhyButton(key: "readiness").body
        _ = ExplanationSheet(key: "readiness").body
    }
}

// MARK: - Explanations v2 (summary, level) and catalog names

@Suite("Explanations v2 and catalog names")
struct ExplanationV2Tests {
    /// Shaped like internal/explain/testdata/v2/readiness_scored.golden.json.
    static let v2 = #"""
    {"key":"readiness","date":"2026-11-20","rule_version":"readiness_score:3","lang":"en",
     "title":"Why this score: 80","value":{"text":"80","band":"fair"},"status":"calculated",
     "blocks":[
      {"type":"summary","level":1,"action":"Keep your usual pace today.","tone":"positive","text":"Your body is ready for effort today."},
      {"type":"equation","level":3,"terms":[{"label":"Base","text":"70"},{"label":"Result","text":"80","result":true}]},
      {"type":"contributions","title":"Components","level":2,"scale":25,"items":[{"label":"HRV","text":"+6.4","value":6.4,"tone":"positive"}]},
      {"type":"hologram","level":2}
     ]}
    """#

    @Test func summaryDecodesFirstWithActionToneAndLevel() throws {
        let r = try JSONDecoder().decode(ExplanationResponse.self, from: Data(Self.v2.utf8))
        #expect(r.blocks.map(\.kind) == [.summary, .equation, .contributions])
        let s = r.blocks[0]
        #expect(s.text == "Your body is ready for effort today.")
        #expect(s.action == "Keep your usual pace today.")
        #expect(s.tone == .positive)
        #expect(s.level == 1)
        #expect(!s.isTechnical)
    }

    @Test func levelThreeIsTechnicalOthersVisible() throws {
        let r = try JSONDecoder().decode(ExplanationResponse.self, from: Data(Self.v2.utf8))
        #expect(r.blocks.filter(\.isTechnical).map(\.kind) == [.equation])
        #expect(r.blocks.filter { !$0.isTechnical }.map(\.kind) == [.summary, .contributions])
    }

    @Test func missingLevelMeansVisible() throws {
        let json = #"{"title":"T","blocks":[{"type":"equation","terms":[]},{"type":"text","text":"x"}]}"#
        let r = try JSONDecoder().decode(ExplanationResponse.self, from: Data(json.utf8))
        #expect(r.blocks.allSatisfy { $0.level == nil && !$0.isTechnical })
    }

    @Test func unknownTypeStaysUnknownAndIsDropped() throws {
        let b = try JSONDecoder().decode(ExplanationBlock.self, from: Data(#"{"type":"hologram","level":1}"#.utf8))
        #expect(!b.kind.isKnown)
        #expect(b.level == 1)
    }

    @Test func badLevelTypeDoesNotFailDecode() throws {
        let b = try JSONDecoder().decode(ExplanationBlock.self, from: Data(#"{"type":"summary","level":"high","text":"a"}"#.utf8))
        #expect(b.kind == .summary)
        #expect(b.level == nil)
    }

    private func metric(_ extra: String) throws -> MetricSummary {
        let json = #"{"name":"sleep_deep","units":"h","count":3,"min":"2026-01-01","max":"2026-01-02"\#(extra)}"#
        return try JSONDecoder().decode(MetricSummary.self, from: Data(json.utf8))
    }

    @Test func catalogFieldsDecodeAndStayOptional() throws {
        let full = try metric(#","display_name":"Deep sleep","short_name":"Deep","plain":"p","good_when":"g","good_direction":"higher_better","unit_label":"hours""#)
        #expect(full.title == "Deep sleep")
        #expect(full.shortName == "Deep")
        #expect(full.goodDirection == "higher_better")
        #expect(full.unitLabel == "hours")
        let bare = try metric("")
        #expect(bare.title == "sleep_deep")
        #expect(bare.shortName == nil && bare.plain == nil)
    }

    @Test @MainActor func stageNamesComeFromCatalogWithFallback() throws {
        let store = MetricNameStore()
        #expect(SleepStageName.localized("Deep", store: store) == SleepStageName.fallback("Deep"))
        store.update([try metric(#","display_name":"Deep sleep","short_name":"Deep (server)""#)])
        #expect(SleepStageName.localized("Deep", store: store) == "Deep (server)")
        #expect(store.name(for: "sleep_deep") == "Deep sleep")
        // No catalog entry for this stage: the local string is the fallback.
        #expect(SleepStageName.localized("Core", store: store) == SleepStageName.fallback("Core"))
        #expect(store.name(for: "unknown_id", fallback: "unknown_id") == "unknown_id")
    }

    @Test @MainActor func emptyCatalogReplacesEntriesAndContext() throws {
        let store = MetricNameStore()
        store.update([try metric(#","display_name":"Deep sleep""#)], context: "server-a|en")
        #expect(store.name(for: "sleep_deep") == "Deep sleep")
        #expect(store.context == "server-a|en")
        store.update([], context: "server-b|ru")
        #expect(store.name(for: "sleep_deep") == nil)
        #expect(store.context == "server-b|ru")
    }

    @Test @MainActor func metricExplanationFollowsCatalog() throws {
        let store = MetricNameStore(metrics: [try metric(#","plain":"Time in deep sleep""#)])
        #expect(store.entries["sleep_deep"]?.plain == "Time in deep sleep")
        store.update([try metric(#","plain":"   ""#)])
        #expect(store.entries["sleep_deep"]?.plain == nil)
        store.update([try metric("")])
        #expect(store.entries["sleep_deep"]?.plain == nil)
    }

    @Test @MainActor func blankNamesAreIgnored() throws {
        let store = MetricNameStore(metrics: [try metric(#","display_name":"  ","short_name":"""#)])
        #expect(store.name(for: "sleep_deep") == nil)
    }
}
