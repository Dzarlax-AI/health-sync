import Foundation
import Testing
@testable import health_sync

/// Today v2 fields of `/api/today-insights` (verdict, monitor, findings,
/// lines, evening) are optional and decode leniently.
@MainActor
struct TodayV2DecodingTests {
    private static let base = """
    "date": "2026-12-07",
    "decision_id": "2026-12-07:easy",
    "snapshot_version": "v1",
    "generation": { "state": "ready", "fresh_for_snapshot": true },
    "primary": {
      "state": "factual_context", "title": "Today", "observation": "o", "meaning": "m",
      "evidence_ids": [], "fallback": false
    },
    "domains": [], "evidence": [], "changes": []
    """

    private func decode(_ extra: String = "") throws -> TodayInsightsResponse {
        let body = extra.isEmpty ? Self.base : Self.base + ",\n" + extra
        return try JSONDecoder().decode(TodayInsightsResponse.self, from: Data("{\(body)}".utf8))
    }

    @Test
    func olderServerWithoutV2FieldsKeepsLegacyLayout() throws {
        let decoded = try decode()
        #expect(decoded.verdict == nil)
        #expect(decoded.monitor.isEmpty)
        #expect(decoded.findings.isEmpty)
        #expect(decoded.lines.isEmpty)
        #expect(decoded.evening == nil)
        #expect(!decoded.usesVerdictLayout)
    }

    @Test
    func decodesFullV2Payload() throws {
        let decoded = try decode("""
        "verdict": {
          "state": "ready", "mode": "easy", "title": "Better take it easy today", "day_part": "morning",
          "reason": "Resting heart rate went up.", "action": { "id": "light_activity", "text": "Choose light activity." },
          "readiness": 52, "assessed_at": "2026-12-07T07:10:00Z", "assessed_label": "Morning assessment · 08:10",
          "updated_at": "2026-12-07T12:00:00Z", "update_reason": "sleep_corrected", "update_label": "Updated at 13:00",
          "reason_finding_key": "rhr_high",
          "revision": { "source": "exact", "input_hash": "abc", "policy_rev": "1" }
        },
        "monitor": [{
          "key": "resting_hr", "label": "Resting HR", "value": 64, "value_text": "64 bpm", "unit": "bpm",
          "usual_low": 52, "usual_high": 58, "range_text": "usual 52–58", "state": "above",
          "state_label": "above usual", "adverse": true, "as_of": "2026-12-07", "note": "overnight",
          "explanation_key": "resting_hr"
        }],
        "findings": [{
          "key": "sleep_debt_3n", "kind": "multiday", "direction": "below", "novelty": "new", "rank": 1,
          "safety": false, "text": "Over 3 nights, 2 h 40 min less", "detail": "Usual: 7 h 35 min",
          "explanation_key": "sleep_duration", "destination": { "kind": "sleep", "id": "sleep" }
        }],
        "lines": [{
          "key": "hrv_low", "kind": "signal", "novelty": "chronic", "text": "HRV below usual for 9 days",
          "destination": { "kind": "section", "id": "recovery" }
        }],
        "evening": { "wake": "07:30", "bedtime": "23:15", "text": "Aim to sleep by 23:15." }
        """)

        let verdict = try #require(decoded.verdict)
        #expect(decoded.usesVerdictLayout)
        #expect(verdict.isReady)
        #expect(verdict.title == "Better take it easy today")
        #expect(verdict.dayPart == "morning")
        #expect(verdict.action?.text == "Choose light activity.")
        #expect(verdict.readiness == 52)
        #expect(verdict.assessedLabel == "Morning assessment · 08:10")
        #expect(verdict.updateReason == "sleep_corrected")
        #expect(verdict.updateLabel == "Updated at 13:00")

        let tile = try #require(decoded.monitor.first)
        #expect(tile.key == "resting_hr")
        #expect(tile.displayValue == "64 bpm")
        #expect(tile.usualLow == 52 && tile.usualHigh == 58)
        #expect(tile.state == "above" && tile.adverse)
        #expect(tile.explanationKey == "resting_hr")
        let position = try #require(tile.rangePosition)
        #expect(position.low < position.high)
        #expect(position.dot > position.high)

        let finding = try #require(decoded.findings.first)
        #expect(finding.kind == "multiday")
        #expect(finding.detail == "Usual: 7 h 35 min")
        #expect(finding.resolvedDestination == .sleep)
        #expect(decoded.lines.first?.novelty == "chronic")
        #expect(decoded.lines.first?.resolvedDestination == .section("recovery"))
        #expect(decoded.evening?.bedtime == "23:15")
    }

    @Test
    func decodesPreliminaryAndNightVerdicts() throws {
        let pre = try #require(try decode("""
        "verdict": { "state": "preliminary", "mode": "easy", "title": "Take it easy", "reason": "No sleep yet.",
          "action": { "id": "light_activity", "text": "Choose light activity." }, "badge": "Preliminary" }
        """).verdict)
        #expect(pre.isPreliminary && !pre.isReady && !pre.isNight)
        #expect(pre.badge == "Preliminary")
        #expect(pre.action?.text == "Choose light activity.")
        #expect(pre.mode == "easy")

        let night = try #require(try decode("""
        "verdict": { "state": "night", "title": "🌙 Time to sleep", "reason": "Rest well.", "badge": 5 }
        """).verdict)
        #expect(night.isNight && !night.isReady)
        #expect(night.title == "🌙 Time to sleep")
        #expect(night.reason == "Rest well.")
        #expect(night.action == nil && night.mode == nil)
        #expect(night.badge == nil)
        #expect(TodayVerdict.knownStates.contains("night") && TodayVerdict.knownStates.contains("preliminary"))
        #expect(try #require(try decode("\"verdict\": { \"state\": \"ready\", \"title\": \"t\" }").verdict).badge == nil)
    }

    @Test
    func nonReadyAndUnknownVerdictStatesDecode() throws {
        for state in ["waiting_sleep", "stale_watch", "no_measurements", "updating", "future_state"] {
            let decoded = try decode("""
            "verdict": { "state": "\(state)", "title": "", "day_part": "future_part", "update_reason": "future_reason" }
            """)
            let verdict = try #require(decoded.verdict)
            #expect(verdict.state == state)
            #expect(!verdict.isReady)
            #expect(verdict.title.isEmpty)
            #expect(verdict.dayPart == "future_part")
            #expect(verdict.reason == nil)
            #expect(verdict.action == nil)
            #expect(decoded.usesVerdictLayout)
        }
    }

    @Test
    func minimalVerdictWithMissingFieldsDecodes() throws {
        let decoded = try decode(#""verdict": {}"#)
        let verdict = try #require(decoded.verdict)
        #expect(verdict.state == "unknown")
        #expect(verdict.title.isEmpty)
        #expect(verdict.assessedLabel == nil)
    }

    @Test
    func malformedV2FieldsDoNotFailTheResponse() throws {
        let decoded = try decode("""
        "verdict": "not-an-object",
        "monitor": { "oops": true },
        "findings": 7,
        "lines": null,
        "evening": { "wake": "07:30" }
        """)
        #expect(decoded.verdict == nil)
        #expect(decoded.monitor.isEmpty)
        #expect(decoded.findings.isEmpty)
        #expect(decoded.lines.isEmpty)
        #expect(decoded.evening == nil)
        #expect(decoded.primary.title == "Today")
    }

    @Test
    func badElementsAreDroppedAndUnknownEnumsKept() throws {
        let decoded = try decode("""
        "verdict": { "state": "ready", "title": "T", "day_part": "morning" },
        "monitor": [
          { "key": "future_metric", "label": "New", "state": "future_state", "state_label": "new" },
          { "label": "no key" },
          { "key": "spo2", "label": "SpO2", "state": "insufficient", "state_label": "not enough data", "value": "bad" }
        ],
        "findings": [
          { "key": "f1", "kind": "future_kind", "novelty": "future_novelty", "text": "Fact",
            "destination": { "kind": "future_dest", "id": "x" } },
          { "key": "f2", "kind": "signal", "novelty": "new" },
          { "key": "f3", "kind": "signal", "novelty": "new", "text": "No destination", "detail": "" }
        ]
        """)
        #expect(decoded.monitor.map(\.key) == ["future_metric", "spo2"])
        #expect(decoded.monitor[0].state == "future_state")
        #expect(decoded.monitor[0].rangePosition == nil)
        #expect(decoded.monitor[1].value == nil)
        #expect(decoded.monitor[1].displayValue == "—")
        #expect(decoded.findings.map(\.key) == ["f1", "f3"])
        #expect(decoded.findings[0].kind == "future_kind")
        #expect(decoded.findings[0].resolvedDestination == .none)
        #expect(decoded.findings[1].destination == nil)
        #expect(decoded.findings[1].detail == nil)
    }

    @Test
    func rangePositionPinsFarValuesToTrackEnds() throws {
        let decoded = try decode("""
        "monitor": [
          { "key": "hrv", "label": "HRV", "value": 41, "usual_low": 36, "usual_high": 48, "state": "usual", "state_label": "as usual" },
          { "key": "resting_hr", "label": "RHR", "value": 120, "usual_low": 52, "usual_high": 58, "state": "above", "state_label": "above" },
          { "key": "wrist_temp", "label": "Temp", "value": 0, "usual_low": 0, "usual_high": 0, "state": "usual", "state_label": "as usual" }
        ]
        """)
        let usual = try #require(decoded.monitor[0].rangePosition)
        #expect(usual.dot >= usual.low && usual.dot <= usual.high)
        #expect(decoded.monitor[1].rangePosition?.dot == 1)
        let flat = try #require(decoded.monitor[2].rangePosition)
        #expect(flat.low <= flat.high)
        #expect(abs(flat.dot - 0.5) < 0.001)
    }

    @Test
    func displayValuePrefersServerTextAndFallsBackToLocaleFormatting() throws {
        let decoded = try decode("""
        "monitor": [
          { "key": "hrv", "label": "ВСР", "value": 31, "value_text": "31 мс", "unit": "мс", "state": "below", "state_label": "ниже обычного" },
          { "key": "respiratory_rate", "label": "Дыхание", "value": 16.8, "unit": "вдохов/мин", "state": "usual", "state_label": "как обычно" },
          { "key": "sleep_duration", "label": "Сон", "value": 8, "unit": "", "state": "usual", "state_label": "как обычно" }
        ]
        """)
        let ru = Locale(identifier: "ru_RU"), en = Locale(identifier: "en_US")
        #expect(decoded.monitor[0].displayValue(locale: en) == "31 мс")
        #expect(decoded.monitor[1].displayValue(locale: ru) == "16,8 вдохов/мин")
        #expect(decoded.monitor[1].displayValue(locale: en) == "16.8 вдохов/мин")
        #expect(decoded.monitor[2].displayValue(locale: ru) == "8")
    }

    @Test
    func monitorRowsSplitTilesByColumns() throws {
        let decoded = try decode("""
        "monitor": [
          { "key": "a", "label": "A", "state": "usual", "state_label": "" },
          { "key": "b", "label": "B", "state": "usual", "state_label": "" },
          { "key": "c", "label": "C", "state": "usual", "state_label": "" }
        ]
        """)
        #expect(TodayMonitorBlock.rows(decoded.monitor, columns: 2).map { $0.map(\.key) } == [["a", "b"], ["c"]])
        #expect(TodayMonitorBlock.rows(decoded.monitor, columns: 1).count == 3)
    }

    @Test
    func findingDestinationsResolve() {
        #expect(InsightDestination.resolve(TodayInsightDestination(kind: "sleep", id: "sleep")) == .sleep)
        #expect(InsightDestination.resolve(TodayInsightDestination(kind: "energy", id: "energy")) == .energy)
        #expect(InsightDestination.resolve(TodayInsightDestination(kind: "section", id: "recovery")) == .section("recovery"))
        #expect(InsightDestination.resolve(TodayInsightDestination(kind: "section", id: "")) == .none)
        #expect(InsightDestination.resolve(nil) == .none)
    }
}
