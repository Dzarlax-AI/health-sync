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
