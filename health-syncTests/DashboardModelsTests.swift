import Foundation
import Testing
@testable import health_sync

@MainActor
struct DashboardModelsTests {
    @Test
    func oxygenChartScalePreservesConventionalBandWithoutClippingLows() {
        let typical = DashboardChartScale.domain(
            for: "blood_oxygen_saturation",
            values: [95, 97],
            isBar: false
        )
        let low = DashboardChartScale.domain(
            for: "blood_oxygen_saturation",
            values: [77.4, 96],
            isBar: false
        )

        #expect(typical == 80...100)
        #expect(low == 77...100)
    }

    @Test
    func serverAxisBoundsReplaceTheClientRuleWithoutClipping() {
        let hint = DashboardChartScale.AxisHint(min: 0, max: 100)
        #expect(DashboardChartScale.domain(for: "walking_asymmetry_percentage", values: [3, 9],
                                           isBar: false, axis: hint) == 0...100)
        // An observed value outside the server's bounds still widens them.
        #expect(DashboardChartScale.domain(for: "blood_oxygen_saturation", values: [77.4, 96], isBar: false,
                                           axis: .init(min: 80, max: 100)) == 77...100)
        // A partial or inverted hint falls back to the client rule.
        let fallback = DashboardChartScale.domain(for: "blood_oxygen_saturation", values: [95, 97], isBar: false)
        #expect(DashboardChartScale.domain(for: "blood_oxygen_saturation", values: [95, 97], isBar: false,
                                           axis: .init(min: 80, max: nil)) == fallback)
        #expect(DashboardChartScale.domain(for: "blood_oxygen_saturation", values: [95, 97], isBar: false,
                                           axis: .init(min: 100, max: 80)) == fallback)
        // Fractional bounds stay as sent while the observations fit inside.
        #expect(DashboardChartScale.domain(for: "ratio", values: [0.3, 0.7], isBar: false,
                                           axis: .init(min: 0.2, max: 0.8)) == 0.2...0.8)
        #expect(DashboardChartScale.AxisHint(min: nil, max: nil).nonEmpty == nil)
        #expect(hint.nonEmpty == hint)
        // Bars keep their zero baseline from Charts.
        #expect(DashboardChartScale.domain(for: "step_count", values: [1, 2], isBar: true, axis: hint) == nil)
    }

    @Test
    func metricResponsesDecodeOptionalAxisAndEchoedWindow() throws {
        let data = try JSONDecoder().decode(MetricDataResponse.self, from: Data("""
        {"metric":"blood_oxygen_saturation","bucket":"day","agg":"AVG","points":[],
         "from":"2026-11-07","to":"2026-12-06","axis_min":80,"axis_max":100}
        """.utf8))
        #expect(data.axisMin == 80 && data.axisMax == 100)
        #expect(data.window == MetricDateWindow(from: "2026-11-07", to: "2026-12-06"))
        let legacy = try JSONDecoder().decode(MetricDataResponse.self, from: Data("""
        {"metric":"step_count","bucket":"day","agg":"SUM","points":[]}
        """.utf8))
        #expect(legacy.axisMin == nil && legacy.window == nil)

        let list = try JSONDecoder().decode([MetricSummary].self, from: Data("""
        [{"name":"blood_oxygen_saturation","units":"%","count":3,"min":"2026-01-01","max":"2026-12-06",
          "axis_min":80,"axis_max":100},
         {"name":"step_count","units":"count","count":3,"min":"2026-01-01","max":"2026-12-06"}]
        """.utf8))
        #expect(list[0].axisMin == 80 && list[0].axisMax == 100)
        #expect(list[1].axisMin == nil && list[1].axisMax == nil)

        let energy = try JSONDecoder().decode(EnergyHistoryResponse.self, from: Data("""
        {"granularity":"day","days":14,"from":"2026-11-23","to":"2026-12-06","points":[]}
        """.utf8))
        #expect(energy.days == 14 && energy.from == "2026-11-23" && energy.to == "2026-12-06")
        let oldEnergy = try JSONDecoder().decode(EnergyHistoryResponse.self, from: Data(#"{"granularity":"day","points":[]}"#.utf8))
        #expect(oldEnergy.days == nil && oldEnergy.from == nil)
    }

    @Test
    func briefingDecodesServerOwnedDailyDecisionAdditively() throws {
        let payload = """
        {
          "date": "2026-09-11",
          "daily_decision": {
            "id": "2026-09-11:moderate",
            "mode": "moderate",
            "label": "Moderate day",
            "reason": "Recovery signals are steady.",
            "signal_keys": ["readiness", "sleep"]
          }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(BriefingResponse.self, from: payload)

        #expect(decoded.dailyDecision?.id == "2026-09-11:moderate")
        #expect(decoded.dailyDecision?.mode == "moderate")
        #expect(decoded.dailyDecision?.signalKeys == ["readiness", "sleep"])
    }

    @Test
    func legacyAIBriefingStillDecodesWithoutDecisionPlan() throws {
        let payload = """
        {
          "date": "2026-09-11",
          "lang": "en",
          "insight": "Legacy insight",
          "blocks": {},
          "generating": false,
          "disabled": false
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(AIBriefingResponse.self, from: payload)

        #expect(decoded.decisionId == nil)
        #expect(decoded.plan == nil)
        #expect((decoded.freshForDecision ?? false) == false)
        #expect(decoded.insight == "Legacy insight")
    }

    @Test
    func aiBriefingDecodesFreshPlanAndEvidenceKeys() throws {
        let payload = """
        {
          "date": "2026-09-11",
          "lang": "en",
          "insight": "",
          "blocks": {},
          "generating": false,
          "disabled": false,
          "decision_id": "2026-09-11:moderate",
          "fresh_for_decision": true,
          "plan": {
            "title": "Moderate day",
            "body": "Keep training easy today.",
            "evidence_keys": ["readiness", "sleep"]
          }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(AIBriefingResponse.self, from: payload)

        #expect(decoded.decisionId == "2026-09-11:moderate")
        #expect(decoded.freshForDecision == true)
        #expect(decoded.plan?.title == "Moderate day")
        #expect(decoded.plan?.evidenceKeys == ["readiness", "sleep"])
    }

    @Test
    func todayInsightsDecodeServerOwnedDomainsWithUnknownEnums() throws {
        let payload = """
        {
          "date": "2026-09-11",
          "decision_id": "2026-09-11:balanced",
          "snapshot_version": "snapshot-v1",
          "generation": { "state": "ready", "fresh_for_snapshot": true },
          "primary": {
            "state": "factual_context",
            "title": "Steady day",
            "observation": "Your signals are consistent.",
            "meaning": "Keep the plan comfortable.",
            "evidence_ids": ["readiness"],
            "fallback": false
          },
          "domains": [{
            "key": "sleep",
            "band": "future-band",
            "data_state": "fresh",
            "summary": "Sleep is available.",
            "insight": {
              "state": "confirmed_personal_evidence",
              "title": "Sleep held steady",
              "observation": "The night is recorded.",
              "meaning": "Recovery is supported.",
              "next_step": { "id": "wind_down", "text": "Keep tonight calm." },
              "evidence_ids": ["sleep"],
              "fallback": false
            },
            "destination": { "kind": "section", "id": "sleep" }
          }],
          "evidence": [],
          "changes": []
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(TodayInsightsResponse.self, from: payload)

        #expect(decoded.decisionID == "2026-09-11:balanced")
        #expect(decoded.generation.freshForSnapshot)
        #expect(decoded.domains.first?.band == "future-band")
        #expect(decoded.domains.first?.insight.nextStep?.id == "wind_down")
    }
}
