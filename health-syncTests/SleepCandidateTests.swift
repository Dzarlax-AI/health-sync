import CryptoKit
import Foundation
import Testing
@testable import health_sync

@MainActor
struct SleepCandidateTests {
    private let now = Date(timeIntervalSince1970: 1_795_208_400)

    @Test func legacyEncodingOmitsCaptureAndLeavesCoverageIdentical() throws {
        let capture = capture([sample("core", .core, hours: 6)])
        let coverage = SleepPeriodCoverage(wakeDate: "2026-11-17", sourceEpoch: "legacy",
            captureCompleteness: "complete", syncGeneration: "fixture",
            coveredIntervalStart: "start", coveredIntervalEnd: "end")
        let days = [coverage]
        let baseline = HealthPayload(metrics: [], sleepPeriodCoverage: days)
        let withCapture = HealthPayload(metrics: [], sleepPeriodCoverage: days, sleepCandidateCapture: capture)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(try encoder.encode(baseline) == encoder.encode(withCapture))
        #expect(baseline.hasUploadableContent == withCapture.hasUploadableContent)
        #expect(!HealthPayload(metrics: [], sleepCandidateCapture: capture).hasUploadableContent)
    }

    @Test func firstPartyAppleHealthBundlesKeepThePilotSourceID() throws {
        let watch = "com.apple.health.3F2504E0-4F89-11D3-9A0C-0305E82C3301"
        #expect(SleepCandidateCapture.isVerifiedBundle(watch, listed: []))
        #expect(SleepCandidateCapture.isVerifiedBundle("example.listed.source", listed: ["example.listed.source"]))
        #expect(!SleepCandidateCapture.isVerifiedBundle("com.example.ring", listed: []))
        #expect(!SleepCandidateCapture.isVerifiedBundle("com.apple.health.", listed: []))
        #expect(!SleepCandidateCapture.isVerifiedBundle("com.apple.healthkit.other", listed: []))
        // The managed pilot identified a verified bundle as "hk-source-v1-" +
        // SHA-256 over the length-prefixed (UInt64 big-endian) UTF-8 bundle.
        // Accepted nights only stay repeats if this formula is unchanged.
        var bytes = Data()
        withUnsafeBytes(of: UInt64(watch.utf8.count).bigEndian) { bytes.append(contentsOf: $0) }
        bytes.append(Data(watch.utf8))
        let pilot = "hk-source-v1-" + SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let verified = SleepCandidateCapture.isVerifiedBundle(watch, listed: [])
        #expect(SleepCandidateCapture.sourceID(bundle: watch, device: nil, verifiedBundleOnly: verified) == pilot)
        // A third-party bundle still needs a device identifier.
        #expect(SleepCandidateCapture.sourceID(bundle: "com.example.ring", device: nil,
            verifiedBundleOnly: SleepCandidateCapture.isVerifiedBundle("com.example.ring", listed: [])) == nil)
    }

    @Test func distinctStreamsAndSeparatedEpisodesKeepTheirOwnIntervals() throws {
        let bundle = "example.synthetic.source"
        let first = try #require(SleepCandidateCapture.sourceID(bundle: bundle, device: "one", verifiedBundleOnly: false))
        let second = try #require(SleepCandidateCapture.sourceID(bundle: bundle, device: "two", verifiedBundleOnly: false))
        #expect(first != second)
        #expect(SleepCandidateCapture.sourceID(bundle: bundle, device: nil, verifiedBundleOnly: false) == nil)
        let rows = [
            sample("watch-short", .core, hours: 0.4, source: first),
            sample("ring", .asleepUnspecified, hours: 6, source: second),
            sample("late-fragment", .core, offset: 9, hours: 0.2, source: first),
            sample("third", .rem, hours: 6, source: "third"),
            sample("fourth", .deep, hours: 6, source: "fourth")
        ]
        var ledger = SleepCandidateLedger(enrollment: UUID())
        try ledger.collect(capture(rows))
        #expect(ledger.nights.count == 5)
        #expect(ledger.nights.filter { $0.input.sourceID == first }.count == 2)
        #expect(ledger.nights.first { $0.input.sourceID == second }?.input.candidate.stages.map(\.kind) == [.asleepUnspecified])
        let before = ledger.nights.map(\.input)
        let renamed = rows.reversed().map {
            SleepCandidateCapture.Sample(sourceID: $0.sourceID, sourceName: "Renamed", stage: $0.stage, zone: $0.zone)
        }
        try ledger.collect(capture(renamed))
        #expect(ledger.nights.map(\.input) == before)
        #expect(ledger.nights.allSatisfy { $0.sourceName == "Renamed" })
        #expect(ledger.pending.count == 1)
    }

    @Test func partialOrEmptyReadRetainsFullNightAndOnlyAFullCorrectionAdvancesRevision() throws {
        var ledger = SleepCandidateLedger(enrollment: UUID())
        let original = [sample("core", .core, hours: 4), sample("rem", .rem, offset: 4, hours: 2)]
        let amended = original + [sample("deep", .deep, offset: 6, hours: 1)]
        try ledger.collect(capture(original))
        let first = try #require(ledger.nights.first)
        try ledger.collect(.init(queryStart: now.addingTimeInterval(3 * 3600), queryEnd: now.addingTimeInterval(24 * 3600),
                                 samples: Array(amended.dropFirst())))
        try ledger.collect(capture([]))
        #expect(ledger.review.retainedNights == [first.input.candidate.id])
        try ledger.collect(capture([original[1]]))
        #expect(ledger.nights.map(\.input) == [first.input])
        #expect(ledger.pending.count == 1)
        try ledger.collect(capture(amended.reversed()))
        try ledger.collect(capture(amended))
        let corrected = try #require(ledger.nights.first)
        #expect(corrected.input.candidate.revision == 2)
        #expect(corrected.input.candidate.id == first.input.candidate.id)
        #expect(corrected.input.candidate.stages.count == 3)
        #expect(ledger.pending.count == 2)
        #expect(ledger.review.retainedNights.isEmpty)
    }

    @Test func historicalZoneControlsCoverageAndAmbiguousZoneIsDeferred() throws {
        let singapore = "Asia/Singapore"
        let stamp = ISO8601DateFormatter()
        let start = try #require(stamp.date(from: "2026-11-16T16:10:00Z"))
        let end = start.addingTimeInterval(3 * 3600)
        let later = sample("late-in-bed", .inBed, offset: 0, hours: 1, zone: nil, origin: end)
        let rows = [sample("core", .core, hours: 3, zone: singapore, origin: start), later]
        let c = SleepCandidateCapture(queryStart: start.addingTimeInterval(-86_400),
                                      queryEnd: end.addingTimeInterval(86_400), samples: rows)
        let episode = try #require(c.episodes.first)
        #expect(episode.lastAsleep == end)
        #expect(episode.coverage()?.start == stamp.date(from: "2026-11-16T04:00:00Z"))
        #expect(episode.coverage()?.end == stamp.date(from: "2026-11-17T04:00:00Z"))
        var ledger = SleepCandidateLedger(enrollment: UUID())
        try ledger.collect(c)
        #expect(ledger.nights.first?.input.candidate.wakeZone == singapore)
        let conflict = rows + [sample("awake", .awake, hours: 1, zone: "Europe/Belgrade", origin: end)]
        try ledger.collect(.init(queryStart: c.queryStart, queryEnd: c.queryEnd, samples: conflict))
        #expect(ledger.review.unknownZone == 1)
        #expect(ledger.nights.first?.input.candidate.revision == 1)
        try ledger.collect(capture([sample("unknown", .core, hours: 6, zone: nil)]))
        #expect(ledger.review.unknownZone == 1)
        #expect(ledger.nights.count == 1)
    }

    @Test func dateCorrectionRequiresBothHistoricalWindowsEvenWithStableHealthKitID() throws {
        let stamp = ISO8601DateFormatter()
        let start = try #require(stamp.date(from: "2026-11-16T16:10:00Z"))
        let old = sample("stable", .core, hours: 3, zone: "Europe/Belgrade", origin: start)
        let changed = sample("stable", .core, hours: 3, zone: "Asia/Singapore", origin: start)
        let firstRead = capture([old])
        let oldWindow = try #require(firstRead.episodes.first?.coverage())
        let newWindow = try #require(capture([changed]).episodes.first?.coverage())
        #expect(oldWindow.end > newWindow.end)
        var ledger = SleepCandidateLedger(enrollment: UUID())
        try ledger.collect(firstRead)
        let original = try #require(ledger.nights.first?.input.candidate)
        try ledger.collect(.init(queryStart: newWindow.start, queryEnd: newWindow.end, samples: [changed]))
        #expect(ledger.nights.first?.input.candidate == original)
        try ledger.collect(capture([changed]))
        #expect(ledger.nights.first?.input.candidate.id == original.id)
        #expect(ledger.nights.first?.input.candidate.wakeZone == "Asia/Singapore")
        #expect(ledger.nights.first?.input.candidate.revision == 2)
    }

    @Test func dstWindowUsesCalendarDays() throws {
        let stamp = ISO8601DateFormatter()
        let start = try #require(stamp.date(from: "2026-10-24T21:00:00Z"))
        let c = capture([sample("dst", .asleepUnspecified, hours: 8, zone: "Europe/Belgrade", origin: start)])
        let window = try #require(c.episodes.first?.coverage())
        #expect(window.duration == 25 * 3600)
    }

    @Test func restartModeHoldAndCredentialRotationKeepOriginalPartitionAndBytes() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let markers = EnrollmentMarkers()
        let a = config(key: "a")
        let b = config(key: "b")
        let aRotated = config(key: "a-rotated")
        let tokenA = authorization()
        let tokenB = authorization()
        var permissions = [a.fingerprint: tokenA, b.fingerprint: tokenB]
        let transport = CandidateTransport()
        var clock = now
        func journal() -> SleepCandidateJournal {
            SleepCandidateJournal(directory: dir, enroll: markers.check)
        }
        func delivery() -> SleepCandidateDelivery {
            SleepCandidateDelivery(journal: journal(), transport: transport) { permissions[$0.fingerprint] }
        }
        func send(_ configuration: SyncConfiguration, through sender: SleepCandidateDelivery) async {
            await sender.deliver(configuration: configuration, clock: { clock }, isCurrent: { true })
        }
        let first = delivery()
        first.capture(capture([sample("core", .core, hours: 6)]), configuration: a, authorization: tokenA)
        let original = try #require(journal().load(endpoint: a.endpoint, authorization: tokenA).pending.first?.packet)
        transport.error = SyncTransportError.network
        await send(a, through: first)
        #expect(transport.requests.map(\.packet) == [original])
        let restarted = delivery()
        await send(a, through: restarted)
        await send(b, through: restarted)
        clock.addTimeInterval(65)
        await send(aRotated, through: restarted)
        #expect(transport.requests.count == 1)
        transport.error = SleepCandidateAcknowledgementError.missing
        await send(a, through: restarted)
        clock.addTimeInterval(1000)
        await send(a, through: restarted)
        #expect(transport.requests.count == 2)
        let confirmed = authorization(profile: tokenA.profileID, enrollment: tokenA.enrollment, allowNewJournal: false)
        permissions[aRotated.fingerprint] = confirmed
        transport.error = nil
        await send(aRotated, through: restarted)
        #expect(transport.requests.map(\.key) == ["a", "a", "a-rotated"])
        #expect(transport.requests.map(\.packet) == [original, original, original])
        let accepted = try journal().load(endpoint: a.endpoint, authorization: tokenA)
        #expect(accepted.pending.isEmpty)
        #expect(accepted.lastAcceptance?.packetID == original.id)
        #expect(accepted.lastAcceptance?.serverID == 1)
        #expect(try journal().load(endpoint: b.endpoint, authorization: tokenB).nights.isEmpty)
    }

    @Test func automaticWriterNeedsNoManagedConfigurationAndRotatesConfirmationDaily() throws {
        let day = Date(timeIntervalSince1970: 1_796_000_000)
        func writer(_ key: String, _ at: Date) -> SleepCandidateAuthorization? {
            SleepCandidateAuthorization.automatic(for: config(key: key), now: at)
        }
        let first = try #require(writer("a", day))
        #expect(writer("a", day.addingTimeInterval(3600)) == first)
        let tomorrow = try #require(writer("a", day.addingTimeInterval(86_400)))
        #expect(tomorrow.confirmation != first.confirmation)
        #expect(tomorrow.profileID == first.profileID)
        #expect(tomorrow.enrollment == first.enrollment)
        #expect(try #require(writer("b", day)).enrollment != first.enrollment)
        #expect(try #require(writer("b", day)).profileID != first.profileID)
        #expect(first.revisionBound && first.observeConfirmedDeletions && first.allowNewJournal)
        #expect(!first.earlyObservations)
        #expect(first.verifiedBundleOnly.isEmpty)
        #expect(first.notBefore == SleepCandidateAuthorization.historyFloor)
    }

    @Test func serverWithFeatureOffIsRetriedOncePerDayWithTheSamePacket() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SleepCandidateJournal(directory: dir, enroll: EnrollmentMarkers().check)
        let uploader = CandidateTransport()
        let configuration = config(key: "a")
        let enrollment = UUID()
        // Recent wall-clock dates: bounded withdrawals only track the last weeks.
        let today = (Date().timeIntervalSince1970 / 86_400).rounded(.down) * 86_400
        var clock = Date(timeIntervalSince1970: today + 3600)
        func writer() -> SleepCandidateAuthorization? {
            SleepCandidateAuthorization.automatic(for: configuration, now: clock)
        }
        let delivery = SleepCandidateDelivery(journal: store, transport: uploader) { _ in writer() }
        let source = try #require(SleepCandidateCapture.sourceID(bundle: "example.synthetic.source", device: "watch", verifiedBundleOnly: false))
        let night = SleepCandidateCapture(queryStart: clock.addingTimeInterval(-5 * 86_400), queryEnd: clock,
            samples: [sample("night", .core, hours: 6, source: source, origin: clock.addingTimeInterval(-20 * 3600))])
        delivery.capture(night, configuration: configuration, authorization: writer())
        func send() async { await delivery.deliver(configuration: configuration, clock: { clock }, isCurrent: { true }) }

        uploader.error = SleepCandidateAcknowledgementError.missing
        await send()
        clock.addTimeInterval(2 * 3600)
        await send()
        #expect(uploader.requests.count == 1)
        clock.addTimeInterval(86_400)
        await send()
        #expect(uploader.requests.count == 2)
        uploader.error = nil
        clock.addTimeInterval(86_400)
        await send()
        #expect(uploader.requests.count == 3)
        #expect(uploader.requests.allSatisfy { $0.packet == uploader.requests[0].packet })
        let ledger = try store.load(endpoint: configuration.endpoint, authorization: try #require(writer()))
        #expect(ledger.pending.isEmpty)
        #expect(ledger.lastAcceptance?.packetID == uploader.requests.last?.packet.id)
    }

    @Test func rejectedPacketIsSkippedAndLaterNightsStillSend() async throws {
        for status in [400, 409, 413, 422] {
            let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = SleepCandidateJournal(directory: dir, enroll: EnrollmentMarkers().check)
            let uploader = CandidateTransport()
            let configuration = config(key: "a")
            let token = authorization()
            let delivery = SleepCandidateDelivery(journal: store, transport: uploader) { _ in token }
            delivery.capture(capture([sample("first-night", .core, hours: 6)]), configuration: configuration, authorization: token)
            delivery.capture(capture([sample("first-night", .core, hours: 6),
                                      sample("second-night", .core, offset: 24, hours: 6)]),
                             configuration: configuration, authorization: token)
            #expect(try store.load(endpoint: configuration.endpoint, authorization: token).pending.count == 2)
            uploader.failures = [SyncTransportError.http(status: status, retryAfter: nil)]
            await delivery.deliver(configuration: configuration, clock: { now }, isCurrent: { true })
            await delivery.deliver(configuration: configuration, clock: { now.addingTimeInterval(86_400) }, isCurrent: { true })
            #expect(uploader.requests.count == 2)
            #expect(uploader.requests[0].packet != uploader.requests[1].packet)
            let ledger = try store.load(endpoint: configuration.endpoint, authorization: token)
            #expect(ledger.pending.isEmpty)
            #expect(ledger.lastAcceptance?.packetID == uploader.requests[1].packet.id)
        }
    }

    @Test func temporaryClientErrorsKeepASingleNightPacketForRetry() async throws {
        for status in [404, 408, 425, 429] {
            let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = SleepCandidateJournal(directory: dir, enroll: EnrollmentMarkers().check)
            let uploader = CandidateTransport()
            let configuration = config(key: "a")
            let token = authorization()
            let delivery = SleepCandidateDelivery(journal: store, transport: uploader) { _ in token }
            delivery.capture(capture([sample("only-night", .core, hours: 6)]), configuration: configuration, authorization: token)
            let retryAfter = now.addingTimeInterval(2 * 3600)
            uploader.failures = [SyncTransportError.http(status: status, retryAfter: retryAfter)]
            await delivery.deliver(configuration: configuration, clock: { now }, isCurrent: { true })
            let held = try store.load(endpoint: configuration.endpoint, authorization: token)
            #expect(held.pending.count == 1)
            #expect(held.pending.first?.retryAt == retryAfter)
            // Retry-After is honored even though the backoff alone is shorter.
            await delivery.deliver(configuration: configuration, clock: { now.addingTimeInterval(3600) }, isCurrent: { true })
            #expect(uploader.requests.count == 1)
            await delivery.deliver(configuration: configuration, clock: { now.addingTimeInterval(3 * 3600) }, isCurrent: { true })
            #expect(uploader.requests.count == 2)
            #expect(uploader.requests[0].packet == uploader.requests[1].packet)
            #expect(try store.load(endpoint: configuration.endpoint, authorization: token).pending.isEmpty)
        }
    }

    @Test func serverErrorsKeepThePacketForRetry() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SleepCandidateJournal(directory: dir, enroll: EnrollmentMarkers().check)
        let uploader = CandidateTransport()
        let configuration = config(key: "a")
        let token = authorization()
        let delivery = SleepCandidateDelivery(journal: store, transport: uploader) { _ in token }
        delivery.capture(capture([sample("core", .core, hours: 6)]), configuration: configuration, authorization: token)
        uploader.error = SyncTransportError.http(status: 503, retryAfter: nil)
        await delivery.deliver(configuration: configuration, clock: { now }, isCurrent: { true })
        await delivery.deliver(configuration: configuration, clock: { now.addingTimeInterval(10) }, isCurrent: { true })
        #expect(uploader.requests.count == 1)
        uploader.error = nil
        await delivery.deliver(configuration: configuration, clock: { now.addingTimeInterval(3600) }, isCurrent: { true })
        #expect(uploader.requests.count == 2)
        #expect(uploader.requests[0].packet == uploader.requests[1].packet)
    }

    @Test func historyFloorSkipsPilotNightsAndCandidateIDsRepeatAcrossJournals() throws {
        let floor = SleepCandidateAuthorization.historyFloor
        let source = try #require(SleepCandidateCapture.sourceID(bundle: "example.synthetic.source", device: "watch", verifiedBundleOnly: false))
        // The night ending 2026-11-21 is already on the server; the next one is not.
        let delivered = sample("delivered", .core, hours: 6, source: source, origin: floor.addingTimeInterval(-4 * 3600))
        let missing = sample("missing", .core, hours: 6, source: source, origin: floor.addingTimeInterval(22 * 3600))
        let input = SleepCandidateCapture(queryStart: floor.addingTimeInterval(-3 * 86_400),
                                          queryEnd: floor.addingTimeInterval(3 * 86_400), samples: [delivered, missing])
        let observedAt = floor.addingTimeInterval(4 * 86_400)
        var first = SleepCandidateLedger(enrollment: UUID())
        try first.collect(input, notBefore: floor, revisionBound: true, observedAt: observedAt)
        #expect(first.nights.map { $0.input.candidate.stages.map(\.id) } == [["missing"]])
        #expect(first.pending.count == 1)
        var recreated = SleepCandidateLedger(enrollment: UUID())
        try recreated.collect(input, notBefore: floor, revisionBound: true, observedAt: observedAt.addingTimeInterval(60))
        #expect(recreated.nights.map(\.input.candidate.id) == first.nights.map(\.input.candidate.id))
        #expect(UUID(uuidString: try #require(first.nights.first?.input.candidate.id)) != nil)
    }

    @Test func resyncAfterAnOutageSendsNewNightsOlderThanTheDeletionWindow() throws {
        let source = try #require(SleepCandidateCapture.sourceID(bundle: "example.synthetic.source", device: "watch", verifiedBundleOnly: false))
        // Three weeks without a sync: the ordinary read covers all of them.
        let later = now.addingTimeInterval(22 * 86_400)
        let rows = (0..<21).map { sample("outage-\($0)", .core, offset: Double($0) * 24, hours: 6, source: source) }
        var ledger = SleepCandidateLedger(enrollment: UUID())
        try ledger.collect(capture(rows), revisionBound: true, boundedWithdrawals: true, observedAt: later)
        let sent = try ledger.pending.flatMap { try $0.packet.candidates() }
        #expect(sent.count == 21)
        #expect(sent.allSatisfy { $0.candidate.revision == 1 })
        #expect(ledger.review.incomplete == 0)
        // The deletion window still bounds revisions of the old nights.
        let amended = rows + [sample("outage-0-deep", .deep, offset: 6, hours: 1, source: source)]
        try ledger.collect(capture(amended), revisionBound: true, boundedWithdrawals: true,
                           observedAt: later.addingTimeInterval(60))
        #expect(ledger.pending.count == 1)
        #expect(ledger.nights.allSatisfy { $0.input.candidate.revision == 1 })
        #expect(ledger.activeDeletionIDs(now: later).count < 21)
    }

    @Test func historyReadSendsNightsOlderThanTheDeletionWindowOnce() throws {
        let source = try #require(SleepCandidateCapture.sourceID(bundle: "example.synthetic.source", device: "watch", verifiedBundleOnly: false))
        let input = capture([sample("old", .core, hours: 6, source: source)])
        let later = now.addingTimeInterval(20 * 86_400)
        var ordinary = SleepCandidateLedger(enrollment: UUID())
        try ordinary.collect(input, revisionBound: true, boundedWithdrawals: true, observedAt: later)
        #expect(ordinary.pending.count == 1)
        try ordinary.collect(input, revisionBound: true, boundedWithdrawals: true, observedAt: later.addingTimeInterval(60))
        #expect(ordinary.pending.count == 1)
        var history = SleepCandidateLedger(enrollment: UUID())
        try history.collect(input, revisionBound: true, boundedWithdrawals: true, observedAt: later, boundedHistory: false)
        #expect(history.pending.count == 1)
        try history.collect(input, revisionBound: true, boundedWithdrawals: true, observedAt: later.addingTimeInterval(60))
        #expect(history.pending.count == 1)
        #expect(history.activeDeletionIDs(now: later).isEmpty)
    }

    @Test func historyReadReachesBackToTheFloorAfterALateUpdate() {
        let floor = SleepCandidateAuthorization.historyFloor
        let day: TimeInterval = 86_400
        func start(_ days: Double, _ bound: Date? = floor) -> Date {
            SleepCandidateAuthorization.historyReadStart(cutoff: floor.addingTimeInterval(days * day), floor: bound)
        }
        #expect(start(14) == floor.addingTimeInterval(-16 * day))
        #expect(start(60) == floor)
        #expect(start(200) == floor.addingTimeInterval(110 * day))
        #expect(start(60, nil) == floor.addingTimeInterval(30 * day))
    }

    @Test func recreatedJournalOnlySendsNightsAfterItWasRecreated() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SleepCandidateJournal(directory: dir, enroll: EnrollmentMarkers().check)
        let configuration = config(key: "a")
        let token = authorization()
        #expect(try store.load(endpoint: configuration.endpoint, authorization: token).historyFloor == nil)
        try FileManager.default.removeItem(at: dir)
        let before = Date()
        let recreated = try store.load(endpoint: configuration.endpoint, authorization: token)
        #expect(recreated.nights.isEmpty)
        #expect(try #require(recreated.historyFloor) >= before)
        let foreign = authorization(profile: token.profileID)
        try FileManager.default.removeItem(at: dir)
        #expect(throws: SleepCandidateJournal.Failure.requiresReconciliation) {
            try store.load(endpoint: configuration.endpoint, authorization: foreign)
        }
    }

    @Test func rotatedCredentialForTheSameEndpointStartsAtRotation() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SleepCandidateJournal(directory: dir, enroll: EnrollmentMarkers().check)
        let first = SleepCandidateAuthorization.automatic(for: config(key: "a"), now: now)
        let rotated = SleepCandidateAuthorization.automatic(for: config(key: "b"), now: now)
        #expect(try store.load(endpoint: config(key: "a").endpoint, authorization: first).historyFloor == nil)
        #expect(try store.load(endpoint: config(key: "b").endpoint, authorization: rotated).historyFloor != nil)
    }

    @Test func refusedMultiNightPacketIsRetriedNightByNight() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SleepCandidateJournal(directory: dir, enroll: EnrollmentMarkers().check)
        let uploader = CandidateTransport()
        let configuration = config(key: "a")
        let token = authorization()
        let delivery = SleepCandidateDelivery(journal: store, transport: uploader) { _ in token }
        delivery.capture(capture([sample("first-night", .core, hours: 6),
                                  sample("second-night", .core, offset: 24, hours: 6)]),
                         configuration: configuration, authorization: token)
        let packed = try store.load(endpoint: configuration.endpoint, authorization: token).pending
        #expect(packed.count == 1)
        #expect(try packed[0].packet.candidates().count == 2)
        uploader.failures = [SyncTransportError.http(status: 409, retryAfter: nil),
                             SyncTransportError.http(status: 409, retryAfter: nil)]
        await delivery.deliver(configuration: configuration, clock: { now }, isCurrent: { true })
        await delivery.deliver(configuration: configuration, clock: { now.addingTimeInterval(86_400) }, isCurrent: { true })
        await delivery.deliver(configuration: configuration, clock: { now.addingTimeInterval(2 * 86_400) }, isCurrent: { true })
        let singles = uploader.requests.dropFirst().map { try? $0.packet.candidates().count }
        #expect(uploader.requests.count == 3)
        #expect(singles == [1, 1])
        #expect(uploader.requests[1].packet != uploader.requests[2].packet)
        #expect(try store.load(endpoint: configuration.endpoint, authorization: token).pending.isEmpty)
    }

    @Test func emptyHistoryReadIsRepeatedAtMostDaily() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SleepCandidateJournal(directory: dir, enroll: EnrollmentMarkers().check)
        let configuration = config(key: "a")
        let token = authorization()
        let delivery = SleepCandidateDelivery(journal: store, transport: CandidateTransport()) { _ in token }
        let attempt = Date()
        #expect(delivery.needsInitialRead(configuration, authorization: token, now: attempt))
        delivery.capture(capture([]), configuration: configuration, authorization: token, initial: true)
        #expect(!delivery.needsInitialRead(configuration, authorization: token, now: attempt.addingTimeInterval(3600)))
        #expect(delivery.needsInitialRead(configuration, authorization: token, now: attempt.addingTimeInterval(25 * 3600)))
    }

    @Test func pendingQueueKeepsOnlyTheNewestPackets() throws {
        var ledger = SleepCandidateLedger(enrollment: UUID())
        for night in 0..<(SleepCandidateLedger.maximumPending + 5) {
            let row = sample("night-\(night)", .core, offset: Double(night) * 24, hours: 6)
            try ledger.collect(.init(queryStart: now.addingTimeInterval(-86_400),
                                     queryEnd: now.addingTimeInterval(200 * 86_400), samples: [row]))
        }
        #expect(ledger.pending.count == SleepCandidateLedger.maximumPending)
        #expect(ledger.pending.last?.packet.body.range(of: Data("night-\(SleepCandidateLedger.maximumPending + 4)".utf8)) != nil)
    }

    @Test func queueBoundKeepsWithdrawalsAndForgetsEvictedNewNightsForReread() throws {
        let source = try #require(SleepCandidateCapture.sourceID(bundle: "example.synthetic.source", device: "watch", verifiedBundleOnly: false))
        var observedAt = now.addingTimeInterval(200 * 86_400)
        func tick() -> Date { observedAt.addTimeInterval(60); return observedAt }
        func wide(_ rows: [SleepCandidateCapture.Sample]) -> SleepCandidateCapture {
            .init(queryStart: now.addingTimeInterval(-40 * 86_400), queryEnd: now.addingTimeInterval(200 * 86_400), samples: rows)
        }
        var ledger = SleepCandidateLedger(enrollment: UUID())
        ledger.initialReadComplete = true
        let withdrawn = sample("withdrawn", .core, offset: -48, hours: 6, source: source)
        try ledger.collect(capture([withdrawn]), revisionBound: true, observedAt: tick())
        var deleted = capture([SleepCandidateCapture.Sample]())
        deleted.confirmedDeletedIntervalIDs = ["withdrawn"]
        try ledger.collect(deleted, revisionBound: true, observedAt: tick())
        func withdrawals(_ ledger: SleepCandidateLedger) throws -> Int {
            try ledger.pending.flatMap { try $0.packet.candidates() }.filter { $0.candidate.withdrawal != nil }.count
        }
        #expect(try withdrawals(ledger) == 1)
        #expect(ledger.nights.isEmpty)

        let rows = (0..<(SleepCandidateLedger.maximumPending + 5)).map {
            sample("night-\($0)", .core, offset: Double($0) * 24, hours: 6, source: source)
        }
        var probe = SleepCandidateLedger(enrollment: UUID())
        try probe.collect(wide([rows[0]]), revisionBound: true, observedAt: observedAt)
        let evictedID = try #require(probe.nights.first?.input.candidate.id)
        let withdrawnID = try #require(ledger.pending.first?.packet.candidates().first?.candidate.id)
        for row in rows {
            try ledger.collect(wide([row]), revisionBound: true, observedAt: tick())
        }
        #expect(ledger.pending.count == SleepCandidateLedger.maximumPending)
        #expect(try withdrawals(ledger) == 1)
        // The first revision of the withdrawn night stays: nothing could regenerate it.
        #expect(try ledger.pending.flatMap { try $0.packet.candidates() }.filter { $0.candidate.id == withdrawnID }.count == 2)
        #expect(!ledger.nights.contains { $0.input.candidate.id == evictedID })
        #expect(!ledger.initialReadComplete)
        #expect(ledger.pending.last?.packet.body.range(of: Data("night-\(SleepCandidateLedger.maximumPending + 4)".utf8)) != nil)

        // The history read derives the evicted night again with the same identity.
        try ledger.collect(wide([rows[0]]), revisionBound: true, observedAt: tick(), boundedHistory: false)
        let reread = try #require(ledger.nights.first { $0.input.candidate.id == evictedID })
        #expect(reread.input.candidate.revision == 1)
    }

    @Test func queueBoundDropsRevisionsOnlyAboveTheHardBound() throws {
        let source = try #require(SleepCandidateCapture.sourceID(bundle: "example.synthetic.source", device: "watch", verifiedBundleOnly: false))
        var observedAt = now.addingTimeInterval(10 * 86_400)
        var ledger = SleepCandidateLedger(enrollment: UUID())
        let base = sample("base", .core, hours: 4, source: source)
        let total = SleepCandidateLedger.maximumRetainedPending + 3
        for revision in 0..<total {
            observedAt.addTimeInterval(60)
            let extra = sample("extra-\(revision)", .rem, offset: 4, hours: 1, source: source)
            try ledger.collect(capture([base, extra]), revisionBound: true, observedAt: observedAt)
        }
        #expect(ledger.nights.first?.input.candidate.revision == total)
        #expect(ledger.pending.count == SleepCandidateLedger.maximumRetainedPending)
    }

    @Test func missingWriterStateCannotBeRecreatedByAnExistingAuthorization() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let journal = SleepCandidateJournal(directory: dir, enroll: EnrollmentMarkers().check)
        let configuration = config(key: "a")
        let resumed = authorization(allowNewJournal: false)
        #expect(throws: SleepCandidateJournal.Failure.requiresReconciliation) {
            try journal.load(endpoint: configuration.endpoint, authorization: resumed)
        }
    }

    @Test func normalEngineSyncContinuesWithFeatureOffAndWithMissingCandidateACK() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SleepCandidateJournal(directory: dir, enroll: EnrollmentMarkers().check)
        let uploader = CandidateTransport()
        let token = authorization()
        var authorized = false
        let delivery = SleepCandidateDelivery(journal: store, transport: uploader) { _ in authorized ? token : nil }
        let legacy = SuccessTestTransport()
        let health = EmptyTestHealthData()
        health.candidateCapture = capture([sample("core", .core, hours: 6)])
        health.metrics = [.init(name: "active_energy", units: "kcal",
                            data: [.qty(date: "2026-11-20 20:00:00 +0000", value: 420, source: "Synthetic")])]
        let legacyState = InMemoryTestSyncState()
        legacyState.value.initialSleepHistoryState = .completed
        let engine = try makeTestSyncEngine(state: legacyState, health: health, transport: legacy,
                                            groups: [.sleep, .activity], candidateDelivery: delivery)
        #expect(await engine.syncNow() == .accepted(points: 1, workouts: 0))
        #expect(health.candidateFetchCount == 0)
        #expect(uploader.requests.isEmpty)

        authorized = true
        uploader.error = SleepCandidateAcknowledgementError.missing
        health.metrics = [.init(name: "active_energy", units: "kcal",
                            data: [.qty(date: "2026-11-20 20:00:00 +0000", value: 500, source: "Synthetic")])]
        #expect(await engine.syncNow() == .accepted(points: 1, workouts: 0))
        #expect(health.candidateFetchCount == 2)
        #expect(uploader.requests.count == 1)
        #expect(legacy.metricUploadCount == 2)
        #expect(legacyState.value.initialSleepHistoryState == .completed)
        #expect(legacyState.value.metrics.acceptedAt != nil)
        #expect(await engine.syncNow() == .accepted(points: 1, workouts: 0))
        #expect(legacy.metricUploadCount == 3)
        #expect(health.candidateFetchCount == 3)
        #expect(uploader.requests.count == 1)
    }

    @Test func disabledBackgroundSyncLeavesPendingSleepCandidatesAlone() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SleepCandidateJournal(directory: dir, enroll: EnrollmentMarkers().check)
        let uploader = CandidateTransport()
        let authorization = authorization()
        let delivery = SleepCandidateDelivery(journal: store, transport: uploader) { _ in authorization }
        let health = EmptyTestHealthData()
        let configuration = config(key: "a")
        delivery.capture(capture([sample("core", .core, hours: 6)]), configuration: configuration, authorization: authorization)
        let engine = try makeTestSyncEngine(health: health, groups: [.sleep], backgroundEnabled: false, candidateDelivery: delivery)
        for reason: SyncReason in [.backgroundTask, .observer, .dailyResync] {
            #expect(await engine.syncNow(reason: reason) == .disabled)
        }
        #expect(health.candidateFetchCount == 0)
        #expect(uploader.requests.isEmpty)
        #expect(try store.load(endpoint: configuration.endpoint, authorization: authorization).pending.count == 1)
    }

    @Test func backgroundExpiryDuringCandidateUploadPreservesLegacyCheckpoint() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SleepCandidateJournal(directory: dir, enroll: EnrollmentMarkers().check)
        let uploader = CandidateTransport()
        let token = authorization()
        let delivery = SleepCandidateDelivery(journal: store, transport: uploader) { _ in token }
        let health = EmptyTestHealthData()
        health.candidateCapture = capture([sample("core", .core, hours: 6)])
        health.metrics = [.init(name: "active_energy", units: "kcal",
                            data: [.qty(date: "2026-11-20 20:00:00 +0000", value: 500, source: "Synthetic")])]
        let state = InMemoryTestSyncState()
        let provider = TestSyncConfiguration()
        let engine = try makeTestSyncEngine(state: state, health: health, groups: [.sleep, .activity],
                                            provider: provider, candidateDelivery: delivery)
        let owner = UUID()
        uploader.onUpload = { engine.cancelCurrentSync(owner: owner) }
        uploader.error = SyncTransportError.cancelled

        #expect(await engine.syncNow(reason: .backgroundTask, owner: owner) == .accepted(points: 1, workouts: 0))
        #expect(state.value.metrics.failure == nil)
        #expect(state.value.metrics.scannedThrough != nil)
        #expect(state.value.completedGeneration == state.value.requestedGeneration)
        #expect(try store.load(endpoint: provider.value.endpoint, authorization: token).pending.count == 1)
    }

    @Test func fullWindowCanReplaceSamplesButASplitRequiresReconciliation() throws {
        var ledger = SleepCandidateLedger(enrollment: UUID())
        try ledger.collect(capture([sample("whole", .core, hours: 6)]))
        let first = try #require(ledger.nights.first?.input.candidate)
        let split = [sample("early", .core, hours: 2), sample("late", .rem, offset: 4, hours: 2)]
        try ledger.collect(capture(split))
        #expect(ledger.nights.count == 1)
        #expect(ledger.nights.first?.input.candidate == first)
        #expect(ledger.review.retainedNights == [first.id])
        try ledger.collect(capture([sample("overlapping-tail", .core, offset: 5.5, hours: 0.5)]))
        #expect(ledger.nights.first?.input.candidate == first)
        try ledger.collect(capture([sample("replacement", .asleepUnspecified, hours: 6)]))
        #expect(ledger.nights.first?.input.candidate.id == first.id)
        #expect(ledger.nights.first?.input.candidate.revision == 2)
        #expect(ledger.pending.count == 2)
    }

    @Test func anchoredBaselineCannotProveDeletionAndScopeSurvivesRestart() throws {
        var evidence = SleepDeletionEvidence(fingerprint: "first", now: now)
        let known: Set<String> = ["observed"]
        func page(_ number: UInt8, _ deleted: [String] = []) -> SleepChangePage {
            .init(anchor: Data([number]), additions: [], deletedIDs: deleted)
        }
        try evidence.apply(page(1, ["observed"]), known: known, now: now)
        try evidence.apply(page(2), known: known, now: now)
        #expect(evidence.confirmed(before: now.addingTimeInterval(1), known: known).isEmpty)
        try evidence.apply(page(3, ["unknown", "observed"]), known: known, now: now)
        #expect(evidence.confirmed(before: now, known: known).isEmpty)
        let bytes = try JSONEncoder().encode(evidence)
        var decoded = try JSONDecoder().decode(SleepDeletionEvidence.self, from: bytes)
        #expect(decoded.belongs(to: "first"))
        #expect(!decoded.belongs(to: "second"))
        #expect(decoded.anchor == Data([3]))
        #expect(decoded.confirmed(before: now.addingTimeInterval(1), known: known) == ["observed"])
        decoded.prune(known: known, now: now.addingTimeInterval(SleepDeletionEvidence.retention))
        #expect(decoded.confirmed(before: .distantFuture, known: known).isEmpty)
    }

    @Test func anchoredDeletionQueuesOneWithdrawalAfterRestartAndAReadableFullWindow() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let markers = EnrollmentMarkers()
        let config = config(key: "anchor-first")
        var configured = authorization()
        configured.revisionBound = true
        configured.observeConfirmedDeletions = true
        let token = configured
        let source = try #require(SleepCandidateCapture.sourceID(bundle: "example.synthetic.source", device: "test-device", verifiedBundleOnly: false))
        let asleep = sample("observed-asleep", .core, hours: 6, source: source)
        let inBed = sample("observed-in-bed", .inBed, hours: 6, source: source)
        let original = capture([asleep, inBed])
        let fullAfterDeletion = capture([inBed])
        let transport = CandidateTransport()
        let ledgerStore = SleepCandidateJournal(directory: dir, enroll: markers.check)
        var clock = now.addingTimeInterval(36 * 3600)
        var pages: [SleepChangePage] = []
        var failure: SleepChangeFailure?
        var requestedAnchors: [Data?] = []
        func page(_ number: UInt8, _ deleted: [String] = []) -> SleepChangePage {
            .init(anchor: Data([number]), additions: [], deletedIDs: deleted)
        }
        func makeDelivery() -> SleepCandidateDelivery {
            SleepCandidateDelivery(journal: SleepCandidateJournal(directory: dir, enroll: markers.check),
                                   transport: transport, readChanges: { _, anchor in
                requestedAnchors.append(anchor)
                if let failure { throw failure }
                return pages.removeFirst()
            }) { _ in token }
        }
        func run(_ input: SleepCandidateCapture, _ next: [SleepChangePage] = [],
                 error: SleepChangeFailure? = nil) async throws -> SleepCandidateLedger {
            pages = next
            failure = error
            clock = clock.addingTimeInterval(60)
            let readStart = clock
            let delivery = makeDelivery() // Reopen the persistent journal for each cycle.
            await delivery.captureWithDeletionEvidence(input, configuration: config, authorization: token,
                sampleReadStartedAt: readStart, clock: { clock }) { true }
            return try ledgerStore.load(endpoint: config.endpoint, authorization: token)
        }
        var ledger = try await run(original, [page(1)])
        let night = try #require(ledger.nights.first)
        #expect(ledger.pending.count == 1)
        ledger = try await run(fullAfterDeletion, [page(2, ["observed-asleep", "never-seen"]), page(3)])
        #expect(ledger.nights.count == 1)
        #expect(ledger.pending.count == 1)
        let partial = SleepCandidateCapture(queryStart: night.window.start.addingTimeInterval(60),
                                            queryEnd: night.window.end, samples: [inBed])
        ledger = try await run(partial, [page(4)])
        #expect(ledger.nights.count == 1)
        ledger = try await run(capture([SleepCandidateCapture.Sample]()), [page(5)])
        #expect(ledger.nights.count == 1)
        ledger = try await run(fullAfterDeletion, error: .unavailable)
        #expect(ledger.deletionEvidence?.anchor == Data([5]))
        #expect(ledger.pending.count == 1)
        ledger = try await run(fullAfterDeletion, [page(6)])
        #expect(ledger.nights.isEmpty)
        #expect(ledger.pending.count == 2)
        #expect(ledger.deletionEvidence?.anchor == Data([6]))
        #expect(requestedAnchors.last == Data([5]))
        ledger = try await run(original, [page(7)])
        #expect(ledger.pending.count == 2)
        #expect(ledger.nights.isEmpty)
    }

    @Test func anchoredReadStartsAfterOrdinaryMetricsCheckpoint() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SleepCandidateJournal(directory: dir, enroll: EnrollmentMarkers().check)
        var configured = authorization()
        configured.revisionBound = true
        configured.observeConfirmedDeletions = true
        let token = configured
        let health = EmptyTestHealthData()
        health.candidateCapture = capture([sample("stage", .core, hours: 6)])
        health.metrics = [.init(name: "active_energy", units: "kcal",
            data: [.qty(date: "2026-11-20 20:00:00 +0000", value: 500, source: "Synthetic")])]
        let state = InMemoryTestSyncState()
        var sawSavedMetrics = false
        let delivery = SleepCandidateDelivery(journal: store, transport: CandidateTransport(), readChanges: { _, _ in
            sawSavedMetrics = state.value.metrics.scannedThrough != nil &&
                state.value.completedGeneration == state.value.requestedGeneration
            throw SleepChangeFailure.unavailable
        }) { _ in token }
        let engine = try makeTestSyncEngine(state: state, health: health, groups: [.sleep, .activity],
                                            candidateDelivery: delivery)
        #expect(await engine.syncNow(reason: .backgroundTask) == .accepted(points: 1, workouts: 0))
        #expect(sawSavedMetrics)
    }

    @Test func invalidAnchorRestartsScopeWithoutReplayingDeletionProof() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledgerStore = SleepCandidateJournal(directory: dir, enroll: EnrollmentMarkers().check)
        let configuration = config(key: "last-checkpoint")
        var configured = authorization()
        configured.revisionBound = true
        configured.observeConfirmedDeletions = true
        let token = configured
        let clock = now.addingTimeInterval(36 * 3600)
        let source = try #require(SleepCandidateCapture.sourceID(bundle: "example.synthetic.source", device: "test", verifiedBundleOnly: false))
        let bed = sample("bed", .inBed, hours: 6, source: source)
        var ledger = try ledgerStore.load(endpoint: configuration.endpoint, authorization: token)
        try ledger.collect(capture([sample("sleep-to-retain", .deep, hours: 6, source: source), bed]),
                           revisionBound: true, observedAt: clock)
        var evidence = SleepDeletionEvidence(fingerprint: configuration.fingerprint, now: clock)
        let known = ledger.activeDeletionIDs(now: clock)
        try evidence.apply(.init(anchor: Data([1]), additions: [], deletedIDs: []), known: known, now: clock)
        try evidence.apply(.init(anchor: Data([2]), additions: [], deletedIDs: ["sleep-to-retain"]), known: known, now: clock)
        ledger.deletionEvidence = evidence
        try ledgerStore.save(ledger, endpoint: configuration.endpoint, authorization: token)
        let delivery = SleepCandidateDelivery(journal: ledgerStore, transport: CandidateTransport(), readChanges: { _, _ in
            throw SleepChangeFailure.invalidAnchor
        }) { _ in token }
        let after = clock.addingTimeInterval(60)
        await delivery.captureWithDeletionEvidence(capture([bed]), configuration: configuration,
            authorization: token, sampleReadStartedAt: after, clock: { after }) { true }
        let loaded = try ledgerStore.load(endpoint: configuration.endpoint, authorization: token)
        #expect(loaded.deletionEvidence?.anchor == nil)
        #expect(loaded.deletionEvidence?.confirmed(before: .distantFuture, known: known).isEmpty == true)
        #expect(loaded.pending.count == 1)
        #expect(loaded.nights.count == 1)
    }

    @Test func firstPartyAppleHealthNightsAreQueuedRevisedAndWithdrawnUnderTheAutomaticWriter() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let markers = EnrollmentMarkers()
        let config = config(key: "first-party")
        let token = SleepCandidateAuthorization.automatic(for: config, now: now)
        #expect(token.revisionBound && token.observeConfirmedDeletions)
        let watch = "com.apple.health.3F2504E0-4F89-11D3-9A0C-0305E82C3301"
        let source = try #require(SleepCandidateCapture.sourceID(bundle: watch, device: nil,
            verifiedBundleOnly: SleepCandidateCapture.isVerifiedBundle(watch, listed: [])))
        #expect(source.hasPrefix("hk-source-v1-"))
        #expect(!SleepCandidateCapture.isDeviceBound(source))
        let floor = SleepCandidateAuthorization.historyFloor
        let origin = floor.addingTimeInterval(22 * 3600)
        let core = sample("watch-core", .core, hours: 5, source: source, origin: origin)
        let deep = sample("watch-deep", .deep, offset: 5, hours: 1, source: source, origin: origin)
        let bed = sample("watch-in-bed", .inBed, hours: 6, source: source, origin: origin)
        func read(_ rows: [SleepCandidateCapture.Sample], firstParty: Bool = true) -> SleepCandidateCapture {
            .init(queryStart: floor.addingTimeInterval(-86_400), queryEnd: floor.addingTimeInterval(4 * 86_400),
                  samples: rows, firstPartySourceIDs: firstParty ? [source] : [])
        }
        let store = SleepCandidateJournal(directory: dir, enroll: markers.check)
        var clock = floor.addingTimeInterval(4 * 86_400)
        var pages: [SleepChangePage] = []
        func page(_ number: UInt8, _ deleted: [String] = []) -> SleepChangePage {
            .init(anchor: Data([number]), additions: [], deletedIDs: deleted)
        }
        func run(_ input: SleepCandidateCapture, _ next: [SleepChangePage]) async throws -> SleepCandidateLedger {
            pages = next
            clock = clock.addingTimeInterval(60)
            let readStart = clock
            let delivery = SleepCandidateDelivery(journal: SleepCandidateJournal(directory: dir, enroll: markers.check),
                                                  transport: CandidateTransport(), readChanges: { _, _ in
                pages.removeFirst()
            }) { _ in token }
            await delivery.captureWithDeletionEvidence(input, configuration: config, authorization: token,
                sampleReadStartedAt: readStart, notBefore: token.notBefore, clock: { clock }) { true }
            return try store.load(endpoint: config.endpoint, authorization: token)
        }
        func sent(_ ledger: SleepCandidateLedger) throws -> [SourcedSleepCandidate] {
            try ledger.pending.flatMap { try $0.packet.candidates() }
        }

        var ledger = try await run(read([core, bed]), [page(1)])
        #expect(ledger.review.incomplete == 0)
        #expect(ledger.isDeviceBound(source))
        let first = try #require(try sent(ledger).first)
        #expect(try sent(ledger).count == 1)
        #expect(first.sourceID == source)
        #expect(first.candidate.revision == 1)
        #expect(first.candidate.coverage?.sourceID == source)
        #expect(!ledger.activeDeletionIDs(now: clock, readableSources: [source]).isEmpty)

        // A stored first-party night is revised like a device-bound one.
        ledger = try await run(read([core, deep, bed]), [page(2)])
        let revision = try #require(try sent(ledger).last)
        #expect(revision.candidate.id == first.candidate.id)
        #expect(revision.candidate.revision == 2)
        #expect(revision.candidate.coverage != nil)

        // Confirmed deletion of every asleep interval withdraws it. The capture
        // no longer carries the first-party mark: the journal remembers it.
        ledger = try await run(read([bed], firstParty: false), [page(3, ["watch-core", "watch-deep"]), page(4)])
        #expect(ledger.nights.count == 1)
        ledger = try await run(read([bed], firstParty: false), [page(5)])
        #expect(ledger.nights.isEmpty)
        let withdrawal = try #require(try sent(ledger).last)
        #expect(withdrawal.sourceID == source)
        #expect(withdrawal.candidate.id == first.candidate.id)
        #expect(withdrawal.candidate.withdrawal != nil)
        #expect(withdrawal.candidate.revision == 3)
    }

    @Test func thirdPartyBundleOnlySourcesStayIneligibleWhenRevisionBound() throws {
        let listed = "example.listed.source"
        let source = try #require(SleepCandidateCapture.sourceID(bundle: listed, device: nil,
            verifiedBundleOnly: SleepCandidateCapture.isVerifiedBundle(listed, listed: [listed])))
        #expect(!SleepCandidateCapture.isFirstPartyBundle(listed))
        let later = now.addingTimeInterval(2 * 86_400)
        var ledger = SleepCandidateLedger(enrollment: UUID())
        // A first-party mark only covers bundle-only IDs, never another source.
        let watch = try #require(SleepCandidateCapture.sourceID(bundle: "com.apple.health.watch", device: nil,
                                                                verifiedBundleOnly: true))
        let input = SleepCandidateCapture(queryStart: now.addingTimeInterval(-40 * 86_400),
            queryEnd: now.addingTimeInterval(40 * 86_400),
            samples: [sample("ring", .core, hours: 6, source: source)], firstPartySourceIDs: [watch])
        try ledger.collect(input, revisionBound: true, boundedWithdrawals: true, observedAt: later)
        #expect(ledger.nights.isEmpty)
        #expect(ledger.pending.isEmpty)
        #expect(ledger.review.incomplete == 1)
        #expect(!ledger.isDeviceBound(source))
        #expect(ledger.isDeviceBound(watch))
        // Without a mark from the capture even the first-party ID is not accepted.
        var unmarked = SleepCandidateLedger(enrollment: UUID())
        try unmarked.collect(capture([sample("watch", .core, hours: 6, source: watch)]),
                             revisionBound: true, boundedWithdrawals: true, observedAt: later)
        #expect(unmarked.nights.isEmpty)
        #expect(unmarked.review.incomplete == 1)
    }

    @Test func ledgersWithoutFirstPartySourcesStillDecode() throws {
        let device = try #require(SleepCandidateCapture.sourceID(bundle: "example.synthetic.source", device: "watch",
                                                                 verifiedBundleOnly: false))
        let watch = try #require(SleepCandidateCapture.sourceID(bundle: "com.apple.health.watch", device: nil,
                                                                verifiedBundleOnly: true))
        var ledger = SleepCandidateLedger(enrollment: UUID())
        try ledger.collect(capture([sample("core", .core, hours: 6, source: device)]), revisionBound: true,
                           observedAt: now.addingTimeInterval(2 * 86_400))
        ledger.noteFirstPartySources([watch, device])
        #expect(ledger.firstPartySourceIDs == [watch])
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(ledger)) as? [String: Any])
        #expect(object["firstPartySourceIDs"] != nil)
        let roundTrip = try JSONDecoder().decode(SleepCandidateLedger.self,
                                                 from: JSONSerialization.data(withJSONObject: object))
        #expect(roundTrip.isDeviceBound(watch))
        object.removeValue(forKey: "firstPartySourceIDs")
        let older = try JSONDecoder().decode(SleepCandidateLedger.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(older.firstPartySourceIDs == nil)
        #expect(!older.isDeviceBound(watch))
        #expect(older.isDeviceBound(device))
        #expect(older.nights.count == 1)
    }

    @Test func firstPartyBundlesMustEndInAUUID() {
        #expect(SleepCandidateCapture.isFirstPartyBundle("com.apple.health.3F2504E0-4F89-11D3-9A0C-0305E82C3301"))
        #expect(SleepCandidateCapture.isFirstPartyBundle("com.apple.health.3f2504e0-4f89-11d3-9a0c-0305e82c3301"))
        #expect(!SleepCandidateCapture.isFirstPartyBundle("com.apple.health."))
        #expect(!SleepCandidateCapture.isFirstPartyBundle("com.apple.health.watch"))
        #expect(!SleepCandidateCapture.isFirstPartyBundle("com.apple.health.3F2504E0-4F89-11D3-9A0C-0305E82C3301.extra"))
        #expect(!SleepCandidateCapture.isFirstPartyBundle("com.apple.healthkit.3F2504E0-4F89-11D3-9A0C-0305E82C3301"))
        #expect(!SleepCandidateCapture.isVerifiedBundle("com.apple.health.watch", listed: []))
        #expect(SleepCandidateCapture.isVerifiedBundle("com.apple.health.watch", listed: ["com.apple.health.watch"]))
    }

    @Test func olderJournalsRepeatTheHistoryReadOnceSoAppleNightsAreSent() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SleepCandidateJournal(directory: dir, enroll: EnrollmentMarkers().check)
        let uploader = CandidateTransport()
        let configuration = config(key: "upgrade")
        let today = (Date().timeIntervalSince1970 / 86_400).rounded(.down) * 86_400
        let clock = Date(timeIntervalSince1970: today + 3600)
        let token = SleepCandidateAuthorization.automatic(for: configuration, now: clock)
        let delivery = SleepCandidateDelivery(journal: store, transport: uploader) { _ in token }
        func send() async { await delivery.deliver(configuration: configuration, clock: { clock }, isCurrent: { true }) }
        let ring = try #require(SleepCandidateCapture.sourceID(bundle: "example.ring", device: "ring", verifiedBundleOnly: false))
        let bundle = "com.apple.health.3F2504E0-4F89-11D3-9A0C-0305E82C3301"
        let watch = try #require(SleepCandidateCapture.sourceID(bundle: bundle, device: nil,
            verifiedBundleOnly: SleepCandidateCapture.isVerifiedBundle(bundle, listed: [])))
        let ringNight = sample("ring-night", .core, hours: 6, source: ring, origin: clock.addingTimeInterval(-2 * 86_400))
        // Outside the ordinary 7-day lookback and after the history floor.
        let watchNight = sample("watch-night", .core, hours: 6, source: watch, origin: clock.addingTimeInterval(-10 * 86_400))
        #expect(watchNight.stage.start > SleepCandidateAuthorization.historyFloor)

        // Before first-party sources were eligible, one device-bound night
        // completed the history read while every Apple night was rejected.
        delivery.capture(.init(queryStart: clock.addingTimeInterval(-30 * 86_400), queryEnd: clock, samples: [ringNight]),
                         configuration: configuration, authorization: token, initial: true)
        await send()
        #expect(uploader.requests.count == 1)
        let file = dir.appending(path: SleepCandidateJournal.partition(configuration.endpoint, token.profileID) + ".json")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(object["initialReadComplete"] as? Bool == true)
        #expect(object["eligibilityVersion"] as? Int == SleepCandidateLedger.currentEligibilityVersion)
        object.removeValue(forKey: "eligibilityVersion")
        object.removeValue(forKey: "firstPartySourceIDs")
        try JSONSerialization.data(withJSONObject: object).write(to: file)

        // Loading the old journal reopens the history read once.
        #expect(delivery.needsInitialRead(configuration, authorization: token, now: clock))
        let upgraded = try store.load(endpoint: configuration.endpoint, authorization: token)
        #expect(upgraded.eligibilityVersion == SleepCandidateLedger.currentEligibilityVersion)
        #expect(!upgraded.initialReadComplete && upgraded.initialReadAttemptedAt == nil)
        let history = SleepCandidateCapture(queryStart: clock.addingTimeInterval(-30 * 86_400), queryEnd: clock,
                                            samples: [ringNight, watchNight], firstPartySourceIDs: [watch])
        delivery.capture(history, configuration: configuration, authorization: token, initial: true,
                         notBefore: SleepCandidateAuthorization.historyReadStart(cutoff: clock, floor: token.notBefore))
        await send()
        #expect(uploader.requests.count == 2)
        let sent = try #require(uploader.requests.last).packet.candidates()
        #expect(sent.map(\.sourceID) == [watch])
        #expect(sent.first?.candidate.stages.map(\.id) == ["watch-night"])
        var ledger = try store.load(endpoint: configuration.endpoint, authorization: token)
        #expect(ledger.pending.isEmpty)
        #expect(ledger.lastAcceptance?.packetID == uploader.requests.last?.packet.id)
        #expect(ledger.initialReadComplete)
        #expect(!delivery.needsInitialRead(configuration, authorization: token, now: clock.addingTimeInterval(2 * 86_400)))

        // The next ordinary sync sends nothing more.
        let ordinary = SleepCandidateCapture(queryStart: clock.addingTimeInterval(-7 * 86_400), queryEnd: clock,
                                             samples: [ringNight], firstPartySourceIDs: [])
        delivery.capture(ordinary, configuration: configuration, authorization: token)
        await send()
        #expect(uploader.requests.count == 2)
        ledger = try store.load(endpoint: configuration.endpoint, authorization: token)
        #expect(ledger.pending.isEmpty)
        #expect(ledger.initialReadComplete)
    }

    @Test func historyReadThatEvictsNightsForARereadStaysIncomplete() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SleepCandidateJournal(directory: dir, enroll: EnrollmentMarkers().check)
        let configuration = config(key: "evict")
        let token = authorization()
        let delivery = SleepCandidateDelivery(journal: store, transport: CandidateTransport()) { _ in token }
        let source = try #require(SleepCandidateCapture.sourceID(bundle: "example.synthetic.source", device: "watch", verifiedBundleOnly: false))
        func wide(_ rows: [SleepCandidateCapture.Sample]) -> SleepCandidateCapture {
            .init(queryStart: now.addingTimeInterval(-40 * 86_400), queryEnd: now.addingTimeInterval(200 * 86_400), samples: rows)
        }
        let rows = (0..<(SleepCandidateLedger.maximumPending + 1)).map {
            sample("night-\($0)", .core, offset: Double($0) * 24, hours: 6, source: source)
        }
        for row in rows.dropLast() {
            delivery.capture(wide([row]), configuration: configuration, authorization: token)
        }
        #expect(try store.load(endpoint: configuration.endpoint, authorization: token).pending.count
                == SleepCandidateLedger.maximumPending)
        // The history read adds one night; the bound evicts the oldest for a reread.
        delivery.capture(wide(rows), configuration: configuration, authorization: token, initial: true)
        let ledger = try store.load(endpoint: configuration.endpoint, authorization: token)
        #expect(ledger.pending.count == SleepCandidateLedger.maximumPending)
        #expect(!ledger.nights.contains { $0.input.candidate.stages.map(\.id) == ["night-0"] })
        #expect(ledger.nights.count == SleepCandidateLedger.maximumPending)
        #expect(!ledger.initialReadComplete)
        #expect(ledger.initialReadAttemptedAt != nil)
    }

    private func sample(_ id: String, _ kind: SleepCandidateStage.Kind, offset: Double = 0, hours: Double,
                        zone: String? = "UTC", source: String = "first", origin: Date? = nil) -> SleepCandidateCapture.Sample {
        let start = (origin ?? now).addingTimeInterval(offset * 3600)
        return .init(sourceID: source, sourceName: "Synthetic", stage: .init(id: id, kind: kind,
                     start: start, end: start.addingTimeInterval(hours * 3600)), zone: zone)
    }

    private func capture<S: Sequence>(_ samples: S) -> SleepCandidateCapture where S.Element == SleepCandidateCapture.Sample {
        .init(queryStart: now.addingTimeInterval(-40 * 86_400), queryEnd: now.addingTimeInterval(40 * 86_400),
              samples: Array(samples))
    }

    private func config(key: String) -> SyncConfiguration {
        .init(endpoint: URL(string: "https://example.test")!, apiKey: key, fingerprint: key, metricGroups: [.sleep],
              workoutsEnabled: false, backgroundEnabled: true, syncOnLaunch: false, interval: 60, workoutHRTimeline: false)
    }

    private func authorization(profile: UUID = UUID(), enrollment: UUID = UUID(),
                               allowNewJournal: Bool = true) -> SleepCandidateAuthorization {
        .init(profileID: profile, enrollment: enrollment, confirmation: UUID(),
              verifiedBundleOnly: [], allowNewJournal: allowNewJournal)
    }
}

@MainActor
private final class EnrollmentMarkers {
    var markers: [String: UUID] = [:]

    func check(_ partition: String, _ enrollment: UUID, _ create: Bool) -> Bool {
        if create {
            guard markers[partition] == nil else { return false }
            markers[partition] = enrollment
            return true
        }
        return markers[partition] == enrollment
    }
}

@MainActor
private final class CandidateTransport: SleepCandidateUploading {
    var requests: [(key: String, packet: SleepCandidatePacket)] = []
    var error: Error?
    var failures: [Error] = []
    var onUpload: (() -> Void)?

    func uploadSleepCandidates(_ packet: SleepCandidatePacket, configuration: SyncConfiguration) async throws -> TransportReceipt {
        requests.append((configuration.apiKey, packet))
        onUpload?()
        if !failures.isEmpty { throw failures.removeFirst() }
        if let error { throw error }
        return .init(id: 1)
    }
}
