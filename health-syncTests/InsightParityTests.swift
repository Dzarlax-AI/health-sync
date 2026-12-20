import Foundation
import Testing
@testable import health_sync

@MainActor
struct InsightParityTests {
    @Test(arguments: ["\n", "\n\n", "\r\n\r\n  "]) func singleHeadingKeepsReviewedTextAndWarnings(separator: String) {
        let text = "🌇 Вечер\(separator)Больше всего движения было утром."
        let story = DaySummary(title: "Итоги дня", text: text, ai: true, context: nil, workout: nil)
        #expect(story.presentation.title == "🌇 Вечер")
        #expect(story.presentation.body == "Больше всего движения было утром.")
        #expect(story.text == text)
        let warning = DaySummary(title: "Осторожно", text: text, ai: true, context: "Причина", workout: nil)
        #expect(warning.presentation.title == "Осторожно")
        #expect(warning.presentation.body == text)
    }

    @Test func partialEvidenceIsOptionalAndBackwardCompatible() throws {
        struct Legacy: Decodable { let text: String }
        for (suffix, expected) in [("", false), ( #","partial_evidence":false"#, false), ( #","partial_evidence":true"#, true)] {
            let data = Data((#"{"text":"A","stance":"neutral""# + suffix + "}").utf8)
            let insight = try JSONDecoder().decode(TodayAIInsight.self, from: data)
            #expect((insight.partialEvidence == true) == expected)
            let previous = try JSONDecoder().decode(Legacy.self, from: data)
            #expect(previous.text == insight.text)
        }
    }

    @Test func storyPreservesWholeSentencesAndNumbers() {
        let parts = DayStoryView.parts("Вчера игра длилась 1.5 часа. Сегодня есть новые данные.")
        #expect(parts.lead == "Вчера игра длилась 1.5 часа.")
        #expect(parts.rest == "Сегодня есть новые данные.")
        #expect(DayStoryView.parts("Tennis yesterday").rest.isEmpty)
        #expect(DayStoryView.parts("Kako je prošlo? Odlično.").rest == "Odlično.")
    }

    @Test func daySummaryRequiresCurrentVerdictAndMatchingReview() throws {
        func decode(fresh: Bool = true, ai: Bool = false, state: String = "ready", reviewed: String? = nil) throws -> TodayInsightsResponse {
            var object: [String: Any] = [
                "date": "2026-09-26", "decision_id": "test", "snapshot_version": "test",
                "generation": ["state": "ready", "fresh_for_snapshot": fresh, "narrative_mode": "preview",
                               "slots": [["key": "overall", "state": "ready", "fresh_for_snapshot": fresh]]],
                "primary": ["state": "context", "title": "Test", "observation": "Test", "meaning": "", "evidence_ids": [], "fallback": true],
                "verdict": ["state": state, "title": "Daily guidance"],
                "day_story": ["title": "Day", "text": "Today's update", "ai": ai,
                              "workout": ["id": "abc", "date": "2026-09-25", "label": "Tennis"]]
            ]
            if let reviewed {
                object["ai_insight"] = ["text": reviewed, "stance": "", "fact_ids": ["synthetic"]]
            }
            return try JSONDecoder().decode(TodayInsightsResponse.self, from: JSONSerialization.data(withJSONObject: object))
        }
        #expect(try decode().liveSummary?.workout?.id == "abc")
        #expect(try decode(ai: true).liveSummary == nil)
        #expect(try decode(ai: true, reviewed: "Today's update").liveSummary?.ai == true)
        #expect(try decode(ai: true, reviewed: "Previous update").liveSummary == nil)
        #expect(try decode(fresh: false).liveSummary == nil)
        #expect(try decode(state: "preliminary").liveSummary == nil)
    }

    @Test func freshSlotsRenderIndependently() throws {
        let value = try InsightFixtures.snapshot(staleSlot: "recovery")
        #expect(value.aiInsight?.stance == "qualify")
        #expect(value.aiInsight?.factIDs == ["synthetic"])
        #expect(value.generation.narrativeMode == "preview")
        #expect(value.visibleAI(for: "overall") != nil)
        #expect(value.visibleAI(for: "sleep") != nil)
        #expect(value.visibleAI(for: "recovery") == nil)
        #expect(value.visibleAI(for: "energy")?.alternativeAction != nil)
    }

    @Test func failedOrDisabledOpinionsNeverReplaceServerFacts() throws {
        for state in ["cold", "generating", "failed", "disabled", "future-state"] {
            let value = try InsightFixtures.snapshot(state: state)
            #expect(value.visibleAI(for: "overall") == nil)
            #expect(!value.primary.observation.isEmpty)
            #expect(value.domains.count == 3)
        }
        #expect(try InsightFixtures.snapshot(mode: "disabled").visibleAI(for: "sleep") == nil)
    }

    @Test func retainedOpinionsSurvivePendingNullAndFailureStates() throws {
        for state in ["cold", "generating", "failed", "ready"] {
            let value = try InsightFixtures.snapshot(state: state, retained: true)
            #expect(value.visibleAI(for: "sleep")?.stale == true)
            #expect(value.visibleAI(for: "sleep")?.sourceDate == "2026-09-25")
            #expect(!value.primary.observation.isEmpty)
        }
        #expect(try InsightFixtures.snapshot(mode: "disabled", retained: true).visibleAI(for: "sleep") == nil)
        #expect(TodayInsightsController.pollDelay(try response(state: "cold"), attempts: 20) == 300)
    }

    @Test func legacyPreviousTextDoesNotAuthorizePlanAndExplicitDisableClearsIt() throws {
        let json = #"{"date":"2026-09-26","lang":"en","insight":"","blocks":{},"generating":true,"disabled":false,"previous":{"source_date":"2026-09-25","text":"Previous opinion"}}"#
        let decoder = JSONDecoder()
        let value = try decoder.decode(AIBriefingResponse.self, from: Data(json.utf8))
        let controller = TodayAIBriefingController()
        controller.apply(value)
        #expect(controller.response?.previous?.text == "Previous opinion")
        #expect(!controller.isPlanFresh(for: "current-decision"))
        let disabled = try decoder.decode(AIBriefingResponse.self, from: Data(json.replacingOccurrences(of: "\"disabled\":false", with: "\"disabled\":true").utf8))
        controller.apply(disabled)
        #expect(controller.response == nil)
    }

    @Test func routesUseDomainInsteadOfLegacyEnergyDestination() throws {
        let value = try InsightFixtures.snapshot()
        #expect(InsightDestination.resolve(domain: value.domain("sleep")!) == .sleep)
        #expect(value.domain("sleep")?.destination.kind == "sleep")
        #expect(value.domain("energy")?.destination.id == "activity")
        #expect(InsightDestination.resolve(domain: value.domain("energy")!) == .energy)
        #expect(InsightDestination.resolve(domain: value.domain("recovery")!) == .section("recovery"))
    }

    @Test func energyHistoryPreservesNegativeValuesAndRejectsHourlyContract() throws {
        #expect(try InsightFixtures.energyHistory().points.first { $0.date == "2026-09-24" }?.currentEOD == -12)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(EnergyHistoryResponse.self, from: Data(#"{"granularity":"hour","points":[]}"#.utf8))
        }
        #expect(try JSONDecoder().decode(EnergyHistoryResponse.self, from: Data(#"{"granularity":"day","points":null}"#.utf8)).points.isEmpty)
    }

    @Test func pollingHonorsProviderBackoffAndSlowsAfterBudget() throws {
        let value = try response(state: "failed", retry: 900)
        #expect(TodayInsightsController.pollDelay(value, attempts: 0) == 900)
        #expect(TodayInsightsController.pollDelay(value, attempts: 10) == 900)
        #expect(TodayInsightsController.pollDelay(try response(state: "disabled"), attempts: 100) == 60)
        #expect(TodayInsightsController.pollDelay(try InsightFixtures.snapshot(mode: "preview"), attempts: 15) == 120)
        #expect(TodayInsightsController.pollDelay(try response(state: "ready"), attempts: 0) == nil)
        #expect(TodayInsightsController.pollDelay(try response(state: "unknown", fresh: false), attempts: 0) == 60)
        #expect(TodayInsightsController.pollDelay(try InsightFixtures.snapshot(staleSlot: "sleep"), attempts: 0) == 60)
    }

    @Test func resetRejectsUncooperativeLateResponse() async throws {
        let gate = SnapshotGate()
        let controller = TodayInsightsController(loader: { await gate.load() }, context: { "account" }, prepare: {})
        let task = Task { await controller.refresh() }
        await gate.waitForRequest()
        controller.reset()
        gate.finish(try InsightFixtures.snapshot())
        await task.value
        #expect(controller.response == nil)
    }

    @Test func changedAccountLocaleOrDayRejectsLateResponse() async throws {
        for change in ["other-account", "other-locale", "next-day"] {
            let gate = SnapshotGate()
            let state = InsightTestState()
            state.identity = "original"
            let controller = TodayInsightsController(loader: { await gate.load() }, context: { state.identity }, prepare: {})
            let task = Task { await controller.refresh() }
            await gate.waitForRequest()
            state.identity = change
            gate.finish(try InsightFixtures.snapshot())
            await task.value
            #expect(controller.response == nil)
        }
    }

    /// A received answer for the same account and day is kept even when the
    /// view's task was cancelled meanwhile (leaving and returning must never
    /// empty the screen); the account/day checks above still reject it.
    @Test func cancellationKeepsReceivedResponseForSameContext() async throws {
        let gate = SnapshotGate()
        let controller = TodayInsightsController(loader: { await gate.load() }, context: { "account" }, prepare: {})
        let task = Task { await controller.refresh() }
        await gate.waitForRequest()
        task.cancel()
        gate.finish(try InsightFixtures.snapshot())
        await task.value
        #expect(controller.response != nil)
    }

    @Test func transientErrorKeepsMarkedFactsButUnauthorizedClearsThem() async throws {
        let state = InsightTestState()
        let controller = TodayInsightsController(loader: {
            if let failure = state.failure { throw failure }
            return try InsightFixtures.snapshot()
        }, context: { "account" }, prepare: {})
        await controller.refresh()
        state.failure = URLError(.notConnectedToInternet)
        await controller.refresh()
        #expect(controller.response != nil)
        #expect(controller.isStale)
        state.failure = ServerError.http(401, nil)
        await controller.refresh()
        #expect(controller.response == nil)
        #expect(controller.unavailable)
    }

    @Test func retainedBriefingDoesNotCountAsSuccessfulRefresh() async throws {
        let state = InsightTestState()
        let controller = TodayInsightsController(loader: {
            if state.fail { throw URLError(.notConnectedToInternet) }
            return try response(state: "ready", bundled: true)
        }, context: { state.identity }, prepare: {})
        await controller.refresh()
        #expect(controller.freshBriefing != nil)
        state.fail = true
        await controller.refresh()
        #expect(controller.response?.briefing != nil)
        #expect(controller.freshBriefing == nil)
    }

    @Test func changedContextClearsPreviousFactsEvenWhenRefreshFails() async throws {
        let state = InsightTestState()
        let controller = TodayInsightsController(loader: {
            if state.fail { throw URLError(.notConnectedToInternet) }
            return try InsightFixtures.snapshot()
        }, context: { state.identity }, prepare: {})
        await controller.refresh()
        state.identity = "new"
        state.fail = true
        await controller.refresh()
        #expect(controller.response == nil)
    }

    @Test func manualRefreshReplacesSleepingPollDeadline() async {
        var requests = 0
        var waits: [Int] = []
        weak var current: TodayInsightsController?
        let controller = TodayInsightsController(loader: {
            requests += 1
            return try response(state: "generating", retry: requests == 1 ? 60 : 900)
        }, context: { "account" }, prepare: {}, sleep: { seconds in
            waits.append(seconds)
            if waits.count > 1 { throw CancellationError() }
            await current?.refresh()
        })
        current = controller
        await controller.run()
        #expect(requests == 2)
        #expect(waits == [60, 900])
    }

    @Test(arguments: [0, 900])
    func manualFailureInterruptsOnlyTheCurrentWait(retry: Int) async {
        var now = ContinuousClock.now
        var requests = 0
        var waits: [Int] = []
        weak var current: TodayInsightsController?
        let controller = TodayInsightsController(loader: {
            requests += 1
            if requests == 2 { throw ServerError.http(503, nil) }
            return try self.response(state: "ready", retry: retry, preview: true)
        }, context: { "account" }, prepare: {}, now: { now }, sleep: { seconds in
            waits.append(seconds)
            if waits.count == 1 {
                now += .seconds(15)
                await current?.refresh()
                #expect(Task.isCancelled)
                try Task.checkCancellation()
            } else if waits.count == 2 {
                #expect(!Task.isCancelled)
                #expect(requests == 2)
                now += .seconds(seconds)
            } else {
                throw CancellationError()
            }
        })
        current = controller
        await controller.run()
        #expect(waits == [max(120, retry), max(12, retry - 15), max(120, retry)])
        #expect(requests == 3)
    }

    @Test func cancellingTodayWhileAsleepDoesNotReschedule() async {
        var waits = 0
        var requests = 0
        var run: Task<Void, Never>?
        let controller = TodayInsightsController(loader: {
            requests += 1
            throw URLError(.timedOut)
        }, context: { "account" }, prepare: {}, sleep: { _ in
            waits += 1
            run?.cancel()
            #expect(Task.isCancelled)
            throw CancellationError()
        })
        let task = Task { await controller.run() }
        run = task
        await task.value
        #expect(waits == 1 && requests == 1)
    }

    @Test func disabledPollsDoNotSpendGenerationBudget() async throws {
        var requests = 0
        var waits = 0
        let controller = TodayInsightsController(loader: {
            requests += 1
            return try response(state: requests <= 12 ? "disabled" : "generating")
        }, context: { "account" }, prepare: {}, sleep: { seconds in
            #expect(seconds == (waits < 22 ? 60 : 300))
            waits += 1
            if waits > 25 { throw CancellationError() }
        })
        await controller.run()
        // Disabled discovery does not spend the budget; pending results then refresh slowly.
        #expect(requests == 26)
    }

    @Test func missingSnapshotFailuresHaveBoundedRetries() async throws {
        var requests = 0
        var waits = 0
        let controller = TodayInsightsController(loader: {
            requests += 1
            throw URLError(.timedOut)
        }, context: { "account" }, prepare: {}, sleep: { _ in
            waits += 1
            if waits > 15 { throw CancellationError() }
        })
        await controller.run()
        #expect(requests == 11)
    }

    @Test func energyHistoryFailureDoesNotDiscardCurrentEnergy() async throws {
        let controller = EnergyDataController(loadBriefing: { try InsightFixtures.briefing() },
            loadHistory: { throw URLError(.timedOut) }, context: { "fixture" })
        await controller.refresh()
        #expect(controller.briefing?.energyBank?.current == 58)
        #expect(controller.historyFailed)
    }

    @Test func slowEnergyHistoryDoesNotBlockCurrentEnergy() async throws {
        var continuation: CheckedContinuation<EnergyHistoryResponse, Never>?
        let controller = EnergyDataController(loadBriefing: { try InsightFixtures.briefing() },
            loadHistory: { await withCheckedContinuation { continuation = $0 } }, context: { "fixture" })
        let task = Task { await controller.refresh() }
        while continuation == nil || controller.briefing == nil { await Task.yield() }
        #expect(controller.briefing?.energyBank != nil)
        #expect(controller.history == nil)
        continuation?.resume(returning: try InsightFixtures.energyHistory())
        await task.value
        #expect(controller.history?.points.count == 14)
    }

    @Test func pendingSlotUsesBudgetEvenIfAggregateIsReady() async throws {
        var requests = 0
        var waits = 0
        let controller = TodayInsightsController(loader: {
            requests += 1
            return try InsightFixtures.snapshot(staleSlot: "recovery")
        }, context: { "account" }, prepare: {}, sleep: { _ in
            waits += 1
            if waits > 15 { throw CancellationError() }
        })
        await controller.run()
        #expect(requests == 16)
    }

    @Test func missingConfigurationShowsEnergyErrorsInsteadOfEndlessLoading() async {
        let controller = EnergyDataController(loadBriefing: { throw ServerError.missingConfig },
            loadHistory: { throw ServerError.missingConfig }, context: { throw ServerError.missingConfig })
        await controller.refresh()
        #expect(controller.briefingFailed)
        #expect(controller.historyFailed)
    }

    @Test func malformedOptionalAIPreservesFactsAndFailsClosed() throws {
        let fact: [String: Any] = ["state": "context", "title": "Facts", "observation": "Available",
                                  "meaning": "", "evidence_ids": [], "fallback": false]
        for badAI: Any in [["stance": "qualify"], ["text": "Unvalidated"], "invalid"] {
            let payload: [String: Any] = ["date": "2026-09-26", "decision_id": "test", "snapshot_version": "test",
                "generation": ["state": "ready", "fresh_for_snapshot": true], "primary": fact, "ai_insight": badAI,
                "domains": [["key": "sleep", "band": "fair", "data_state": "partial", "summary": "Sleep",
                             "insight": fact, "ai_insight": badAI, "destination": ["kind": "sleep", "id": "sleep"]]]]
            let value = try JSONDecoder().decode(TodayInsightsResponse.self, from: JSONSerialization.data(withJSONObject: payload))
            #expect(value.primary.observation == "Available")
            #expect(value.domain("sleep")?.insight.observation == "Available")
            #expect(value.visibleAI(for: "overall") == nil)
            #expect(value.visibleAI(for: "sleep") == nil)
        }
    }

    @Test func malformedSlotsDoNotAuthorizeAIThroughAggregateFallback() throws {
        let fact: [String: Any] = ["state": "context", "title": "Facts", "observation": "Available",
                                  "meaning": "", "evidence_ids": [], "fallback": false]
        for slots: Any in [[["key": "overall", "state": "ready"]], "invalid", [["state": "ready"]]] {
            let payload: [String: Any] = ["date": "2026-09-26", "decision_id": "test", "snapshot_version": "test",
                "generation": ["state": "ready", "fresh_for_snapshot": true, "slots": slots],
                "primary": fact, "ai_insight": ["text": "Opinion", "stance": "qualify"]]
            let value = try JSONDecoder().decode(TodayInsightsResponse.self, from: JSONSerialization.data(withJSONObject: payload))
            #expect(value.primary.observation == "Available")
            #expect(value.visibleAI(for: "overall") == nil)
        }
    }

    @Test func energyLifecycleLoadsOnceAndReloadsOnDayAccountOrLanguageChange() async throws {
        var identity = "day-one"
        var waits = 0
        var briefingLoads = 0
        var historyLoads = 0
        let controller = EnergyDataController(loadBriefing: {
            briefingLoads += 1
            return try InsightFixtures.briefing()
        }, loadHistory: {
            historyLoads += 1
            return try InsightFixtures.energyHistory()
        }, context: { identity }, sleep: {
            waits += 1
            if waits == 2 { identity = "day-two" }
            if waits == 4 { identity = "other-account" }
            if waits == 6 { identity = "other-language" }
            if waits == 8 { throw CancellationError() }
        })
        await controller.run()
        #expect(briefingLoads == 4)
        #expect(historyLoads == 4)
        #expect(controller.briefing?.energyBank != nil)
    }

    @Test func temporaryErrorsRetryFiveTimesWithAndWithoutSavedFacts() async throws {
        for saved in [false, true] {
            var waits: [Int] = []
            var succeed = saved
            let controller = TodayInsightsController(loader: {
                if succeed { return try self.response(state: "ready") }
                if waits.isEmpty { throw ServerError.http(503, nil) }
                if waits.count == 1 { throw ServerError.http(429, nil) }
                throw URLError(.timedOut)
            }, context: { "account" }, prepare: {}, sleep: { seconds in
                waits.append(seconds)
                if waits.count == 7 { throw CancellationError() }
            })
            if saved { await controller.refresh(); succeed = false }
            await controller.run()
            #expect(waits == [12, 12, 12, 12, 12, 60, 60])
            #expect(controller.isStale == saved)
        }
    }

    @Test func successRestartsQuickRetriesAndHonorsPendingDelay() async {
        var waits: [Int] = []
        let controller = TodayInsightsController(loader: {
            if waits.count == 5 { return try InsightFixtures.firstUpload() }
            throw URLError(.notConnectedToInternet)
        }, context: { "account" }, prepare: {}, sleep: { seconds in
            waits.append(seconds)
            if waits.count == 7 { throw CancellationError() }
        })
        await controller.run()
        #expect(waits == [12, 12, 12, 12, 12, 20, 12])
    }

    @Test func newerFailureWinsOverAnOlderSuccess() async throws {
        let gate = SnapshotGate()
        var fail = false
        let controller = TodayInsightsController(loader: {
            if fail { throw ServerError.http(401, nil) }
            return await gate.load()
        }, context: { "account" }, prepare: {})
        let older = Task { await controller.refresh() }
        await gate.waitForRequest()
        fail = true
        await controller.refresh()
        gate.finish(try InsightFixtures.snapshot())
        await older.value
        #expect(controller.unavailable && controller.response == nil)
    }

    @Test(arguments: ["ready", "generating"])
    func failedRefreshCannotShortenAnOutstandingServerWindow(state: String) async {
        var first = true
        var now = ContinuousClock.now
        var waits: [Int] = []
        let controller = TodayInsightsController(loader: {
            if first { return try self.response(state: state, retry: 900, preview: true) }
            throw ServerError.http(503, nil)
        }, context: { "account" }, prepare: {}, now: { now }, sleep: { seconds in
            waits.append(seconds)
            throw CancellationError()
        })
        await controller.refresh()
        first = false
        now += .milliseconds(15_500)
        await controller.run()
        #expect(waits == [885])
    }

    @Test func permanentFailuresDoNotRetryQuickly() async {
        for error in [ServerError.http(401, nil), .http(403, nil), .missingConfig,
                      .redirected(to: "login"), .decode("invalid", sample: "")] {
            var waits: [Int] = []
            let controller = TodayInsightsController(loader: { throw error },
                context: { "account" }, prepare: {}, sleep: { seconds in
                    waits.append(seconds)
                    throw CancellationError()
                })
            await controller.run()
            #expect(waits == [60])
        }
    }

    @Test(arguments: [false, true])
    func firstUploadUsesTheBundledStatusEvenWhenReplacingAFreshAnswer(replacing: Bool) async throws {
        var previous = replacing
        let controller = TodayInsightsController(loader: {
            if previous { return try InsightFixtures.snapshot() }
            return try InsightFixtures.firstUpload()
        }, context: { "account" }, prepare: {})
        if previous {
            await controller.refresh()
            let earlier = try #require(controller.response)
            #expect(earlier.verdict?.state != "updating" && !earlier.domains.isEmpty)
            previous = false
        }
        await controller.refresh()
        let value = try #require(controller.response)
        #expect(!controller.isStale && !controller.unavailable)
        #expect(value.verdict?.state == "updating" && value.domains.isEmpty)
        #expect(value.date == "2026-12-10" && value.briefing?.today == "2026-12-11")
        #expect(value.briefing?.dailyDecision == nil && value.briefing?.guidanceRaw == nil)
        #expect(value.aiInsight == nil && value.liveSummary == nil)
        #expect(TodayScreenLayout(usesVerdict: value.usesVerdictLayout, unavailable: controller.unavailable) == .verdict)
        let detail = try InsightFixtures.firstUpload(includeToday: false)
        #expect(detail.domains.isEmpty && detail.screen == nil && detail.briefing == nil)
        let screen = try #require(value.screen)
        #expect(screen.catalog == 5 && screen.date == value.date)
        guard case .ringRow(let hero) = screen.hero else { Issue.record("Missing server rings"); return }
        #expect(TodayTarget(hero.items.first?.navigation) == .energy())
        for inline in [false, true] {
            let blocks = ScreenBlockPresentation.renderedBlocks(screen, statusFirst: inline)
            let block = try #require(blocks.dropFirst(inline ? 0 : 1).first)
            guard case .callout(let status) = block else { Issue.record("Missing status"); return }
            #expect(status.common.id == "today.verdict" && status.title == value.verdict?.title)
            #expect(status.body == value.verdict?.reason)
        }
        for attempt in 0..<3 { #expect(TodayInsightsController.pollDelay(value, attempts: attempt) == 20) }
        #expect(TodayInsightsController.pollDelay(value, attempts: 3) == 60)
    }

    private func response(state: String, retry: Int = 0, fresh: Bool = true, bundled: Bool = false,
                          preview: Bool = false) throws -> TodayInsightsResponse {
        var generation: [String: Any] = ["state": state, "fresh_for_snapshot": fresh, "retry_after_seconds": retry]
        if preview { generation["narrative_mode"] = "preview" }
        var object: [String: Any] = ["date": "2026-09-26", "decision_id": "test", "snapshot_version": "test",
            "generation": generation,
            "primary": ["state": "context", "title": "Test", "observation": "Test", "meaning": "", "evidence_ids": [], "fallback": true]]
        if bundled { object["briefing"] = ["date": "2026-09-26"] }
        return try JSONDecoder().decode(TodayInsightsResponse.self, from: JSONSerialization.data(withJSONObject: object))
    }
}

@MainActor
private final class SnapshotGate {
    var continuation: CheckedContinuation<TodayInsightsResponse, Never>?
    func load() async -> TodayInsightsResponse {
        await withCheckedContinuation { continuation = $0 }
    }
    func waitForRequest() async { while continuation == nil { await Task.yield() } }
    func finish(_ value: TodayInsightsResponse) { continuation?.resume(returning: value); continuation = nil }
}

@MainActor
private final class InsightTestState {
    var identity = "old"
    var failure: Error?
    var fail = false
}
