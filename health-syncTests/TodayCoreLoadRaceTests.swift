import Foundation
import Testing
@testable import health_sync

/// Today's core load must never end on the empty "No data yet" block while
/// the server answered: overlapping loads, cancelled view tasks and remounts
/// (build 1.2 (6) regression) all keep the received briefing.
@MainActor
struct TodayCoreLoadRaceTests {
    @Test func cancelledNewerLoadDoesNotDiscardOlderSuccess() async throws {
        let gate = BriefingGate()
        let core = gate.controller()
        let older = Task { await core.load() }
        await gate.waitForRequests(1)
        let newer = Task { await core.load() }
        await gate.waitForRequests(2)

        // The view's task is cancelled (disappear / remount) before the newer
        // request answers; then the older request's answer arrives.
        newer.cancel()
        await newer.value
        gate.finish(0, date: "2026-12-11")
        await older.value

        #expect(core.briefing?.date == "2026-12-11")
        #expect(core.loadError == nil)
        #expect(core.isLoading == false)
        #expect(core.interrupted == false)
        #expect(core.hasAnswer)
    }

    @Test func cancelledLoadWithoutDataStaysLoadingNotEmpty() async throws {
        let gate = BriefingGate()
        let core = gate.controller()
        let load = Task { await core.load() }
        await gate.waitForRequests(1)
        load.cancel()
        await load.value

        #expect(core.briefing == nil)
        #expect(core.loadError == nil)
        // Not an answer: the view shows the loading state and loads again.
        #expect(core.hasAnswer == false)
        #expect(core.interrupted)

        let retry = Task { await core.load() }
        await gate.waitForRequests(2)
        gate.finish(1, date: "2026-12-11")
        await retry.value
        #expect(core.briefing?.date == "2026-12-11")
        #expect(core.interrupted == false)
    }

    @Test func remountedLoadKeepsDataAlreadyShown() async throws {
        let gate = BriefingGate()
        let core = gate.controller()
        let first = Task { await core.load() }
        await gate.waitForRequests(1)
        gate.finish(0, date: "2026-12-10")
        await first.value

        // Appearing again starts a load that is cancelled at once.
        let reappear = Task { await core.load() }
        await gate.waitForRequests(2)
        reappear.cancel()
        await reappear.value

        #expect(core.briefing?.date == "2026-12-10")
        #expect(core.loadError == nil)
        #expect(core.interrupted == false)
        #expect(core.isLoading == false)
    }

    @Test func olderAnswerNeverReplacesNewerPublishedOne() async throws {
        let gate = BriefingGate()
        let core = gate.controller()
        let older = Task { await core.load() }
        await gate.waitForRequests(1)
        let newer = Task { await core.load() }
        await gate.waitForRequests(2)

        gate.finish(1, date: "new")
        await newer.value
        #expect(core.isLoading, "the older load is still running")
        gate.finish(0, date: "old")
        await older.value

        #expect(core.briefing?.date == "new")
        #expect(core.isLoading == false)
    }

    @Test func resetDropsAnswerFromPreviousAccount() async throws {
        let gate = BriefingGate()
        let core = gate.controller()
        let load = Task { await core.load() }
        await gate.waitForRequests(1)
        core.reset()
        gate.finish(0, date: "previous-account")
        await load.value

        #expect(core.briefing == nil)
        #expect(core.hasAnswer == false)
    }

    @Test func resetAfterBriefingDropsPreviousAccountsHistoryAndNight() async throws {
        var history: CheckedContinuation<[ReadinessPoint], Never>?
        var night: CheckedContinuation<SleepNight?, Never>?
        let core = TodayCoreController(
            fetchBriefing: { try JSONDecoder().decode(BriefingResponse.self, from: Data(#"{"date":"old"}"#.utf8)) },
            fetchHistory: { await withCheckedContinuation { history = $0 } },
            fetchNight: { await withCheckedContinuation { night = $0 } })
        let load = Task { await core.load() }
        while core.briefing == nil || history == nil || night == nil { await Task.yield() }
        core.reset()
        let point = try JSONDecoder().decode(ReadinessPoint.self, from: Data(#"{"date":"old","score":50}"#.utf8))
        history?.resume(returning: [point])
        night?.resume(returning: nil)
        await load.value

        #expect(core.briefing == nil)
        #expect(core.history.isEmpty)
        #expect(core.lastLoadedAt == nil)
    }

    @Test func onlyNewestLoadShowsErrorsAndCancellationIsNeverOne() async throws {
        let gate = BriefingGate()
        let core = gate.controller()
        let older = Task { await core.load() }
        await gate.waitForRequests(1)
        let newer = Task { await core.load() }
        await gate.waitForRequests(2)

        gate.fail(0, URLError(.timedOut))
        await older.value
        #expect(core.loadError == nil, "a newer load is still running")

        gate.fail(1, URLError(.cancelled))
        await newer.value
        #expect(core.loadError == nil)
        #expect(core.interrupted)
    }

    // MARK: Appearing (tab switches)

    @Test func leavingTodayDoesNotCancelTheAppearanceLoad() async throws {
        let gate = BriefingGate()
        let core = gate.controller()
        // The tab's task is cancelled when the user switches away mid-load.
        let appear = Task { await core.loadOnAppear() }
        await gate.waitForRequests(1)
        appear.cancel()
        gate.finish(0, date: "2026-12-11")
        await appear.value

        #expect(gate.requests == 1)
        #expect(core.briefing?.date == "2026-12-11")
        #expect(core.interrupted == false)
        #expect(core.isLoading == false)
    }

    @Test func returningWhileLoadingJoinsTheRunningLoad() async throws {
        let gate = BriefingGate()
        let core = gate.controller()
        let first = Task { await core.loadOnAppear() }
        await gate.waitForRequests(1)
        first.cancel()
        let second = Task { await core.loadOnAppear() }
        await Task.yield()
        gate.finish(0, date: "2026-12-11")
        await first.value
        await second.value

        #expect(gate.requests == 1, "a return to Today must not start a second briefing")
        #expect(core.briefing?.date == "2026-12-11")
    }

    @Test func returningToFreshTodayKeepsTheAnswer() async throws {
        let gate = BriefingGate()
        let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
        let core = gate.controller(clock: clock)
        let first = Task { await core.loadOnAppear() }
        await gate.waitForRequests(1)
        gate.finish(0, date: "2026-12-11")
        await first.value

        clock.now += TodayCoreController.appearMaxAge - 1
        await core.loadOnAppear()
        #expect(gate.requests == 1)

        clock.now += 2
        let stale = Task { await core.loadOnAppear() }
        await gate.waitForRequests(2)
        gate.finish(1, date: "2026-12-12")
        await stale.value
        #expect(core.briefing?.date == "2026-12-12")
    }

    @Test func midnightEndsFreshnessEvenWithinMaxAge() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Belgrade")!
        let beforeMidnight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 23, minute: 59, second: 50))!
        let gate = BriefingGate()
        let clock = TestClock(beforeMidnight)
        let core = gate.controller(clock: clock, calendar: calendar)
        let first = Task { await core.loadOnAppear() }
        await gate.waitForRequests(1)
        gate.finish(0, date: "2026-12-11")
        await first.value

        clock.now += 20   // 00:00:10, well within the max age
        let nextDay = Task { await core.loadOnAppear() }
        await gate.waitForRequests(2)
        gate.finish(1, date: "2026-12-12")
        await nextDay.value
        #expect(core.briefing?.date == "2026-12-12")
    }

    @Test func appearanceAfterAnErrorLoadsAgain() async throws {
        let gate = BriefingGate()
        let core = gate.controller()
        let first = Task { await core.loadOnAppear() }
        await gate.waitForRequests(1)
        gate.fail(0, URLError(.timedOut))
        await first.value
        #expect(core.loadError != nil)

        let again = Task { await core.loadOnAppear() }
        await gate.waitForRequests(2)
        gate.finish(1, date: "2026-12-11")
        await again.value
        #expect(core.briefing?.date == "2026-12-11")
        #expect(core.loadError == nil)
    }

    @Test func resetDoesNotJoinThePreviousAccountsLoad() async throws {
        let gate = BriefingGate()
        let core = gate.controller()
        let old = Task { await core.loadOnAppear() }
        await gate.waitForRequests(1)
        core.reset()
        let fresh = Task { await core.loadOnAppear() }
        await gate.waitForRequests(2)
        gate.finish(0, date: "previous-account")
        gate.finish(1, date: "2026-12-11")
        await old.value
        await fresh.value
        #expect(core.briefing?.date == "2026-12-11")
    }

    // MARK: Insights

    @Test func insightsAnswerSurvivesInvalidationOnDisappear() async throws {
        var continuation: CheckedContinuation<TodayInsightsResponse, Never>?
        let controller = TodayInsightsController(loader: { await withCheckedContinuation { continuation = $0 } },
                                                 context: { "account" }, prepare: {})
        let task = Task { await controller.refresh() }
        while continuation == nil { await Task.yield() }
        controller.invalidateRequest()
        continuation?.resume(returning: try InsightFixtures.snapshot())
        await task.value
        #expect(controller.response != nil)
    }

    @Test func insightsErrorAfterInvalidationIsNotShown() async throws {
        var continuation: CheckedContinuation<Void, Never>?
        let controller = TodayInsightsController(loader: {
            await withCheckedContinuation { continuation = $0 }
            throw URLError(.timedOut)
        }, context: { "account" }, prepare: {})
        let task = Task { await controller.refresh() }
        while continuation == nil { await Task.yield() }
        controller.invalidateRequest()
        continuation?.resume()
        await task.value
        #expect(controller.unavailable == false)
    }
}

@MainActor
private final class TestClock {
    var now: Date
    init(_ now: Date) { self.now = now }
}

/// Holds each briefing request until the test answers it. A cancelled
/// request throws `CancellationError`, as URLSession does.
@MainActor
private final class BriefingGate {
    private var pending: [Int: CheckedContinuation<BriefingResponse, Error>] = [:]
    private var cancelled: Set<Int> = []
    private(set) var requests = 0
    private var registered = 0

    func controller(clock: TestClock? = nil, calendar: Calendar = .current) -> TodayCoreController {
        let clock = clock ?? TestClock(Date())
        return TodayCoreController(fetchBriefing: { [self] in try await self.request() },
                            fetchHistory: { [] },
                            fetchNight: { nil },
                            clock: { clock.now },
                            calendar: calendar)
    }

    private func request() async throws -> BriefingResponse {
        let index = requests
        requests += 1
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                registered += 1
                if cancelled.contains(index) {
                    continuation.resume(throwing: CancellationError())
                } else {
                    pending[index] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancel(index) }
        }
    }

    private func cancel(_ index: Int) {
        cancelled.insert(index)
        pending.removeValue(forKey: index)?.resume(throwing: CancellationError())
    }

    func waitForRequests(_ count: Int) async {
        while registered < count { await Task.yield() }
    }

    func finish(_ index: Int, date: String) {
        let briefing = try! JSONDecoder().decode(BriefingResponse.self, from: Data(#"{"date":"\#(date)"}"#.utf8))
        pending.removeValue(forKey: index)?.resume(returning: briefing)
    }

    func fail(_ index: Int, _ error: Error) {
        pending.removeValue(forKey: index)?.resume(throwing: error)
    }
}
