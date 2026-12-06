import Foundation
import Testing
@testable import health_sync

@MainActor
struct DaytimeRuleTests {
    private func decode(_ extra: String) throws -> NotificationPreferencesResponse {
        try JSONDecoder().decode(NotificationPreferencesResponse.self, from: Data("""
        {
          "morning_weekday_hour": 8, "morning_weekend_hour": 9,
          "evening_weekday_hour": 20, "evening_weekend_hour": 21,
          "daytime_enabled": true, "daytime_start_hour": 9, "daytime_end_hour": 21,
          "push_morning_report": true, "push_evening_report": true, "push_checkins": true,
          "push_daytime_updates": true, "push_digests_nudges": true,
          "inbox_enabled": true, "apns_push_enabled": true,
          "active_push_devices_count": 1\(extra)
        }
        """.utf8))
    }

    private func response(rules: [DaytimeRulePreference]?) throws -> NotificationPreferencesResponse {
        var prefs = try decode("")
        prefs.daytimeRules = rules
        return prefs
    }

    private let sleepRule = DaytimeRulePreference(
        id: "sleep_analysis_update", title: "Sleep analysis", description: "Sleep desc", enabled: true)
    private let verdictRule = DaytimeRulePreference(
        id: "verdict_change", title: "Verdict", description: "Verdict desc", enabled: true)

    @Test
    func decodesWithoutDaytimeRulesField() throws {
        #expect(try decode("").daytimeRules == nil)
    }

    @Test
    func decodesRulesInServerOrderIgnoringUnknownKeys() throws {
        let prefs = try decode("""
        , "daytime_rules": [
          {"id": "sleep_analysis_update", "title": "T1", "description": "D1", "enabled": true, "future": 1},
          {"id": "verdict_change", "title": "T2", "description": "D2", "enabled": false}
        ], "unknown_top": "x"
        """)
        #expect(prefs.daytimeRules?.map(\.id) == ["sleep_analysis_update", "verdict_change"])
        #expect(prefs.daytimeRules?.map(\.enabled) == [true, false])
        #expect(prefs.daytimeRules?.first?.title == "T1")
    }

    @Test
    func malformedRuleEntryIsDroppedWithoutBreakingResponse() throws {
        let prefs = try decode("""
        , "daytime_rules": [
          {"id": "ok", "title": "T", "description": "D", "enabled": true},
          {"id": "bad", "title": "T"},
          "garbage"
        ]
        """)
        #expect(prefs.daytimeRules?.map(\.id) == ["ok"])
        // A wrong-typed field is treated as absent, not as an error.
        #expect(try decode(#", "daytime_rules": "nope""#).daytimeRules == nil)
    }

    @Test
    func requestOmitsDaytimeRulesKeyWhenNilAndEncodesMapWhenSet() throws {
        let plain = try JSONEncoder().encode(NotificationPreferencesRequest(pushCheckins: false))
        #expect(String(decoding: plain, as: UTF8.self).contains("daytime_rules") == false)

        let toggled = try JSONEncoder().encode(NotificationPreferencesRequest(daytimeRules: ["verdict_change": false]))
        let object = try #require(try JSONSerialization.jsonObject(with: toggled) as? [String: Any])
        #expect(object.keys.sorted() == ["daytime_rules"])
        #expect(object["daytime_rules"] as? [String: Bool] == ["verdict_change": false])
    }

    @Test
    func toggleAppliesOptimisticallyAndSendsOnlyChangedId() async throws {
        let model = DaytimeRuleToggleModel()
        model.load([sleepRule, verdictRule])
        var sent: [NotificationPreferencesRequest] = []
        var flipped = verdictRule
        flipped.enabled = false
        let reply = try response(rules: [sleepRule, flipped])

        await model.set("verdict_change", enabled: false) { request in
            // Optimistic: already off while the request is in flight.
            #expect(model.isEnabled("verdict_change") == false)
            #expect(model.pending == ["verdict_change"])
            sent.append(request)
            return reply
        }

        #expect(sent.count == 1)
        #expect(sent.first?.daytimeRules == ["verdict_change": false])
        #expect(sent.first?.pushCheckins == nil)
        #expect(model.rules.map(\.enabled) == [true, false])
        #expect(model.pending.isEmpty)
        #expect(model.errorMessage == nil)
    }

    @Test
    func failedToggleRollsBackAndReportsError() async {
        let model = DaytimeRuleToggleModel()
        model.load([sleepRule, verdictRule])

        await model.set("sleep_analysis_update", enabled: false) { _ in
            #expect(model.isEnabled("sleep_analysis_update") == false)
            throw ServerError.http(500, "boom")
        }

        #expect(model.isEnabled("sleep_analysis_update") == true)
        #expect(model.rules == [sleepRule, verdictRule])
        #expect(model.pending.isEmpty)
        #expect(model.errorMessage?.isEmpty == false)
    }

    @Test
    func toggleKeepsRulesWhenResponseOmitsThem() async throws {
        let model = DaytimeRuleToggleModel()
        model.load([sleepRule])
        let reply = try response(rules: nil)
        await model.set("sleep_analysis_update", enabled: false) { _ in reply }
        #expect(model.rules.count == 1)
        #expect(model.isEnabled("sleep_analysis_update") == false)
    }

    @Test
    func unchangedOrUnknownRuleSendsNothing() async {
        let model = DaytimeRuleToggleModel()
        model.load([sleepRule])
        var calls = 0
        await model.set("sleep_analysis_update", enabled: true) { _ in calls += 1; throw ServerError.missingConfig }
        await model.set("missing", enabled: false) { _ in calls += 1; throw ServerError.missingConfig }
        #expect(calls == 0)
    }

    @Test
    func overlappingToggleIsRejectedWhileInFlight() async throws {
        let model = DaytimeRuleToggleModel()
        model.load([sleepRule, verdictRule])
        var flipped = sleepRule
        flipped.enabled = false
        let reply = try response(rules: [flipped, verdictRule])
        var release: CheckedContinuation<Void, Never>?
        var secondCalls = 0

        let first = Task { @MainActor in
            await model.set("sleep_analysis_update", enabled: false) { _ in
                await withCheckedContinuation { release = $0 }
                return reply
            }
        }
        while release == nil { await Task.yield() }
        #expect(model.isBusy)

        let accepted = await model.set("verdict_change", enabled: false) { _ in
            secondCalls += 1
            return reply
        }
        #expect(accepted == false)
        #expect(secondCalls == 0)
        #expect(model.isEnabled("verdict_change") == true)

        release?.resume()
        #expect(await first.value == true)
        #expect(model.isBusy == false)
    }

    @Test
    func successAppliesOnlyRequestedRuleButAdoptsServerOrderAndTitles() async throws {
        let model = DaytimeRuleToggleModel()
        model.load([sleepRule, verdictRule])
        // Snapshot is stale for verdict (says off) and reorders/retitles.
        let staleVerdict = DaytimeRulePreference(
            id: "verdict_change", title: "Renamed", description: "Verdict desc", enabled: false)
        var flipped = sleepRule
        flipped.enabled = false
        let reply = try response(rules: [staleVerdict, flipped])

        await model.set("sleep_analysis_update", enabled: false) { _ in reply }

        #expect(model.rules.map(\.id) == ["verdict_change", "sleep_analysis_update"])
        #expect(model.rules.first?.title == "Renamed")
        #expect(model.isEnabled("verdict_change") == true)
        #expect(model.isEnabled("sleep_analysis_update") == false)
    }

    @Test
    func saveGateIsRejectedWhileRuleInFlightAndBlocksToggles() async throws {
        let model = DaytimeRuleToggleModel()
        model.load([sleepRule])
        var release: CheckedContinuation<Void, Never>?
        let reply = try response(rules: nil)
        let toggle = Task { @MainActor in
            await model.set("sleep_analysis_update", enabled: false) { _ in
                await withCheckedContinuation { release = $0 }
                return reply
            }
        }
        while release == nil { await Task.yield() }
        var ran = false
        let result: Void? = await model.runExclusive { ran = true }
        #expect(result == nil)
        #expect(ran == false)
        release?.resume()
        await toggle.value

        // Save holds the gate: a toggle during save is rejected.
        var rejected = true
        _ = await model.runExclusive {
            rejected = await model.set("sleep_analysis_update", enabled: true) { _ in reply } == false
        }
        #expect(rejected)
        #expect(model.isEnabled("sleep_analysis_update") == false)
    }

    @Test
    func requestConfigurationSnapshotRejectsChangedServer() throws {
        func cfg(_ host: String, _ key: String) -> ServerClient.ClientConfiguration {
            let base = URL(string: "https://\(host)")!
            return ServerClient.ClientConfiguration(
                base: base, key: key,
                fingerprint: UserDefaultsSyncConfiguration.fingerprint(endpoint: base, apiKey: key))
        }
        let original = cfg("a.example", "k1")
        // Unchanged: the captured snapshot is used.
        let same = try ServerClient.resolveRequestConfiguration(captured: original, current: { cfg("a.example", "k1") })
        #expect(same.base == original.base)
        // Server URL or key changed meanwhile: abort, never send to the new server.
        #expect(throws: ServerError.self) {
            try ServerClient.resolveRequestConfiguration(captured: original, current: { cfg("b.example", "k1") })
        }
        #expect(throws: ServerError.self) {
            try ServerClient.resolveRequestConfiguration(captured: original, current: { cfg("a.example", "k2") })
        }
        // No snapshot: live configuration.
        let live = try ServerClient.resolveRequestConfiguration(captured: nil, current: { cfg("b.example", "k1") })
        #expect(live.base.host == "b.example")
    }
}
