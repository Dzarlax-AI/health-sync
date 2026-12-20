import Foundation
import Testing
@testable import health_sync

@MainActor
struct PostSyncRefreshTests {
    private final class Log {
        var answers: [SyncCalculation]
        var account: String? = "a"
        var statuses = 0, refreshes = 0
        var sleeps: [TimeInterval] = []
        var clock = ContinuousClock.now
        /// How long each status answer takes.
        var statusTime: TimeInterval = 0
        var onSleep: (@MainActor () async throws -> Void)?
        init(_ answers: [SyncCalculation]) { self.answers = answers }
    }

    private func cycle(_ log: Log) -> PostSyncRefresh {
        PostSyncRefresh(status: {
            log.statuses += 1
            log.clock += .seconds(log.statusTime)
            return log.answers.count > 1 ? log.answers.removeFirst() : log.answers[0]
        }, account: { log.account }, sleep: {
            log.sleeps.append($0)
            log.clock += .seconds($0)
            try await log.onSleep?()
        }, now: { log.clock })
    }

    @Test(arguments: [0, 14, 15, 125])
    func viewerResumesFromTheLastRead(age: Int) async {
        let now = ContinuousClock.now
        var waits: [Duration] = []
        var reads = 0
        let viewer = ViewerRefresh(account: { "a" }, sleep: { delay in
            waits.append(delay)
            throw CancellationError()
        }, now: { now })
        await viewer.run(lastRead: now - .seconds(age)) { reads += 1 }
        #expect(reads == (age >= 15 ? 1 : 0))
        #expect(waits == [.seconds(age >= 15 ? 120 : 120 - age)])
    }

    @Test func viewerWaitsForSlowReadsAndStopsOnCancel() async {
        var waits: [Duration] = []
        var reads = 0
        var reading = false
        let viewer = ViewerRefresh(account: { "a" }, sleep: { delay in
            #expect(!reading)
            waits.append(delay)
            if waits.count == 3 { withUnsafeCurrentTask { $0?.cancel() } }
            if waits.count > 3 { throw CancellationError() }
        })
        let task = Task {
            await viewer.run(lastRead: nil) {
                #expect(!reading)
                reading = true
                await Task.yield()
                reads += 1
                reading = false
            }
        }
        await task.value
        #expect(waits == Array(repeating: Duration.seconds(120), count: 3))
        #expect(reads == 2)
    }

    @Test(arguments: ["active", "hidden", "other account", "new manual request"])
    func foregroundReadWaitsOnceForThePreviousGeneration(outcome: String) async throws {
        var owner = "a"
        var reads = 0
        var waits = 0
        let viewer = ViewerRefresh(account: { owner }, sleep: { _ in
            waits += 1
            throw CancellationError()
        })
        let gate = viewer.reads
        let previous = try #require(await gate.begin(automatic: false))
        func foreground() async {
            await viewer.run(lastRead: .now - .seconds(20)) { reads += 1 }
        }
        let first = Task { await foreground() }
        for _ in 0..<200 where !gate.hasPendingRead { await Task.yield() }
        #expect(gate.hasPendingRead && reads == 0)
        first.cancel()
        let next = Task { await foreground() }
        await first.value
        #expect(reads == 0 && waits == 0 && gate.current == previous)
        if outcome == "hidden" { next.cancel() }
        if outcome == "other account" { owner = "b" }
        if outcome == "new manual request" {
            let manual = try #require(await gate.begin(automatic: false))
            gate.finish(manual)
        }
        gate.finish(previous)
        await next.value
        #expect(reads == (outcome == "active" ? 1 : 0))
        #expect(waits == (outcome == "hidden" ? 0 : 1))
        #expect(gate.current == nil && !gate.hasPendingRead)
    }

    @Test func viewerRestartsForAnotherAccountAndRechecksMissingConfiguration() async {
        var owner: String? = "a"
        var waits = 0
        var reads: [String] = []
        let viewer = ViewerRefresh(account: { owner }, sleep: { _ in
            waits += 1
            switch waits {
            case 1: owner = "b"
            case 2: break
            case 3, 4: owner = nil
            case 5: owner = "c"
            default: throw CancellationError()
            }
        })
        await viewer.run(lastRead: nil) { reads.append("\(waits):\(owner ?? "none")") }
        #expect(reads == ["2:b", "5:c"])
    }

    @Test func rereadsWhenTheCalculationEnds() async {
        let log = Log([.running(retryAfter: 15), .running(retryAfter: 15), .finished])
        #expect(await cycle(log).run(refreshNow: true) { log.refreshes += 1 })
        #expect(log.refreshes == 2)
        #expect(log.statuses == 3)
        #expect(log.sleeps == [15, 15])
    }

    @Test(arguments: [SyncCalculation.finished, .unknown])
    func withoutTheMarkThereIsOneLateReread(answer: SyncCalculation) async {
        let log = Log([answer])
        #expect(await cycle(log).run(refreshNow: true) { log.refreshes += 1 })
        #expect(log.refreshes == 2 && log.statuses == 1)
        #expect(log.sleeps == [PostSyncRefresh.fallbackDelay])
    }

    @Test func aFailedPollKeepsWaitingForTheCalculation() async {
        let log = Log([.running(retryAfter: 20), .unknown, .finished])
        #expect(await cycle(log).run(refreshNow: false) { log.refreshes += 1 })
        #expect(log.refreshes == 1)
        #expect(log.sleeps == [20, PostSyncRefresh.defaultRetry])
    }

    @Test(arguments: [nil, 0, 15, 4000] as [TimeInterval?])
    func requestsAreLimited(retry: TimeInterval?) async {
        let log = Log([.running(retryAfter: retry)])
        #expect(await cycle(log).run(refreshNow: true) { log.refreshes += 1 })
        #expect(log.refreshes == 2)
        #expect(log.statuses <= 20)
        #expect(log.sleeps.allSatisfy { PostSyncRefresh.retryRange.contains($0) })
        #expect(log.sleeps.reduce(0, +) < PostSyncRefresh.waitLimit + PostSyncRefresh.retryRange.upperBound)
    }

    @Test func slowAnswersCountTowardsTheLimit() async {
        let log = Log([.running(retryAfter: 15)])
        log.statusTime = 30
        #expect(await cycle(log).run(refreshNow: false) { log.refreshes += 1 })
        #expect(log.statuses == 5 && log.refreshes == 1)
    }

    @Test func aRenamedChartKeepsItsValues() throws {
        func chart(_ json: String) throws -> SectionChart { try JSONDecoder().decode(SectionChart.self, from: Data(json.utf8)) }
        let old = try chart(#"{"metric":"step_count","agg":"sum","label":"Steps","unit":"steps"}"#)
        let renamed = try chart(#"{"metric":"step_count","agg":"sum","label":"Daily steps","unit":"steps"}"#)
        let other = try chart(#"{"metric":"step_count","agg":"avg","label":"Steps","unit":"steps"}"#)
        let values = SectionChart.carry([old: 7], to: [renamed, other])
        #expect(values[renamed] == 7)
        #expect(values[other] == nil)
        #expect(values[old] == nil)
        #expect(SectionChart.carry([old: 7, renamed: 9], to: [renamed])[renamed] == 9)
    }

    @Test func anotherAccountEndsTheCycle() async {
        let log = Log([.running(retryAfter: 15)])
        log.onSleep = { log.account = "b" }
        #expect(await cycle(log).run(refreshNow: false) { log.refreshes += 1 } == false)
        #expect(log.refreshes == 0 && log.statuses == 1)
        log.account = nil
        #expect(await cycle(log).run(refreshNow: true) { log.refreshes += 1 } == false)
        #expect(log.refreshes == 0)
    }

    @Test func cancellationEndsTheCycle() async {
        let log = Log([.running(retryAfter: 15)])
        log.onSleep = { try await Task.sleep(for: .seconds(60)) }
        let cycle = cycle(log)
        let task = Task { await cycle.run(refreshNow: true) { log.refreshes += 1 } }
        while log.sleeps.isEmpty { await Task.yield() }
        task.cancel()
        #expect(await task.value == false)
        #expect(log.refreshes == 1 && log.statuses == 1)
    }

    /// A cycle cut short leaves its sync open; a later sync covers both.
    @Test func aNewSyncReplacesTheOpenOne() {
        let opened = Date(timeIntervalSince1970: 1_800_000_000)
        var trigger = PostSyncTrigger()
        #expect(trigger.refreshNow(for: opened) == nil)
        trigger.appeared(now: opened)
        let first = opened.addingTimeInterval(10), second = opened.addingTimeInterval(20)
        #expect(trigger.refreshNow(for: first) == true)
        #expect(trigger.refreshNow(for: first) == true)
        #expect(trigger.refreshNow(for: second) == true)
        trigger.finished(second)
        #expect(trigger.refreshNow(for: second) == nil)
        #expect(trigger.refreshNow(for: first) == nil)
    }

    @Test func openingAScreenFollowsOnlyARecentSync() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var trigger = PostSyncTrigger()
        trigger.appeared(now: now)
        // The screen has just loaded itself, so only the later re-read is left.
        #expect(trigger.refreshNow(for: now.addingTimeInterval(-20)) == false)
        #expect(trigger.refreshNow(for: now.addingTimeInterval(-3600)) == nil)
        // A sync that came while the screen was hidden is followed on return.
        trigger.appeared(now: now.addingTimeInterval(7200))
        #expect(trigger.refreshNow(for: now.addingTimeInterval(3600)) == false)
    }

    @Test func onlyThePreviewModeMarksTheCalculation() throws {
        func read(_ json: String) throws -> SyncCalculation {
            SyncCalculation(try JSONDecoder().decode(TodayInsightsGeneration.self, from: Data(json.utf8)))
        }
        #expect(try read(#"{"state":"generating","narrative_mode":"preview","retry_after_seconds":15}"#) == .running(retryAfter: 15))
        #expect(try read(#"{"state":"generating","narrative_mode":"preview"}"#) == .running(retryAfter: nil))
        #expect(try read(#"{"state":"generating"}"#) == .finished)
        #expect(try read(#"{"state":"ready","narrative_mode":"preview"}"#) == .finished)
    }

    private final class Server {
        var fails = false
        var day = "day1"
        /// Whether values were on screen while each failing request ran.
        var shown: [Bool] = []
        weak var controller: EnergyDataController?
    }

    @Test func quietEnergyAccessLossIsVisibleAlongsideRetainedValues() async {
        var failure: ServerError?
        let controller = EnergyDataController(loadBriefing: {
            if let failure { throw failure }
            return try InsightFixtures.briefing()
        }, loadHistory: {
            if let failure { throw failure }
            return try InsightFixtures.energyHistory()
        }, context: { "fixture" })
        await controller.refresh()
        for error in [ServerError.http(401, nil), .http(403, nil), .missingConfig] {
            failure = error
            await controller.refresh(quiet: true, automatic: true)
            #expect(controller.briefing != nil && controller.history != nil)
            #expect(controller.briefingFailed && controller.historyFailed)
            #expect(controller.refreshError?.needsSettings == true)
        }
        failure = nil
        await controller.refresh(quiet: true, automatic: true)
        #expect(!controller.briefingFailed && !controller.historyFailed)
    }

    @Test func quietEnergyRefreshKeepsShownValues() async {
        let server = Server()
        let controller = EnergyDataController(loadBriefing: {
            if server.fails { server.shown.append(server.controller?.briefing != nil); throw URLError(.timedOut) }
            return try InsightFixtures.briefing()
        }, loadHistory: {
            if server.fails { throw URLError(.timedOut) }
            return try InsightFixtures.energyHistory()
        }, context: { server.day })
        server.controller = controller
        await controller.refresh()
        server.fails = true
        await controller.refresh(quiet: true)
        #expect(server.shown == [true])
        #expect(controller.briefing != nil && controller.history != nil)
        #expect(!controller.briefingFailed && !controller.historyFailed)
        // Another day or account never keeps the old reserve.
        server.day = "day2"
        await controller.refresh(quiet: true)
        #expect(server.shown == [true, false])
        #expect(controller.briefing == nil && controller.briefingFailed && controller.historyFailed)
    }
}
