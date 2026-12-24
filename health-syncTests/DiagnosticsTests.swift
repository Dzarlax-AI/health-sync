import Foundation
import Testing
@testable import health_sync

@MainActor
struct DiagnosticsTests {
    private let start = Date(timeIntervalSince1970: 1_796_000_000)
    private let secret = "diag-secret-key-0123456789"

    private func config(key: String? = nil, groups: Set<MetricGroup> = [.sleep, .vitals]) -> SyncConfiguration {
        let endpoint = URL(string: "https://health.example.test")!
        let key = key ?? secret
        return SyncConfiguration(endpoint: endpoint, apiKey: key,
                                 fingerprint: UserDefaultsSyncConfiguration.fingerprint(endpoint: endpoint, apiKey: key),
                                 metricGroups: groups, workoutsEnabled: true, backgroundEnabled: true,
                                 syncOnLaunch: true, interval: 900, workoutHRTimeline: true)
    }

    private func app() -> DiagnosticsInput.App {
        .init(version: "1.2", build: "34", gitRevision: nil, systemVersion: "26.0", deviceModel: "iPhone18,1")
    }

    // MARK: - Tap counter

    @Test func fiveTapsWithinWindowOpen() {
        var counter = DiagnosticsTapCounter()
        let results = (0..<5).map { counter.register(at: start.addingTimeInterval(Double($0) * 0.5)) }
        #expect(results == [false, false, false, false, true])
        #expect(counter.taps.isEmpty)
    }

    @Test func slowTapsDoNotOpen() {
        var counter = DiagnosticsTapCounter()
        let results = (0..<8).map { counter.register(at: start.addingTimeInterval(Double($0) * 1.0)) }
        #expect(!results.contains(true))
    }

    @Test func sequenceRestartsAfterOpeningAndAfterAGap() {
        var counter = DiagnosticsTapCounter()
        var opened: [Bool] = []
        for i in 0..<4 { opened.append(counter.register(at: start.addingTimeInterval(Double(i) * 0.1))) }
        // A long pause drops the earlier taps.
        opened.append(counter.register(at: start.addingTimeInterval(10)))
        for i in 1..<4 { opened.append(counter.register(at: start.addingTimeInterval(10 + Double(i) * 0.1))) }
        opened.append(counter.register(at: start.addingTimeInterval(10.5)))
        opened.append(counter.register(at: start.addingTimeInterval(10.6)))
        #expect(opened == [false, false, false, false, false, false, false, false, true, false])
    }

    @Test func clockMovingBackwardsDropsFutureTaps() {
        var counter = DiagnosticsTapCounter()
        for i in 0..<4 { _ = counter.register(at: start.addingTimeInterval(100 + Double(i))) }
        let opened = counter.register(at: start)
        #expect(!opened)
        #expect(counter.taps == [start])
    }

    // MARK: - Report

    @Test func reportHasNoSecretAndShortensFingerprintAndEndpoint() throws {
        let configuration = config()
        var state = SyncPersistedState.empty(fingerprint: configuration.fingerprint)
        state.metrics.failure = SyncFailure(code: .transport, message: "Server unavailable")
        state.metrics.scannedThrough = start
        let input = DiagnosticsInput(
            generatedAt: start, app: app(),
            server: .init(endpoint: URL(string: "https://health.example.test/api/v1?token=abc")!,
                          fingerprint: configuration.fingerprint, metricGroups: configuration.metricGroups,
                          workoutsEnabled: true),
            syncState: state,
            history: [SyncEntry(date: start, points: 3, success: false, error: "HTTP 500")],
            sleep: .init(uploadEnabled: true, profileID: UUID(), peek: nil),
            push: .init(enabled: false, environment: "sandbox"))
        let text = DiagnosticsReportBuilder.plainText(input)
        #expect(!text.contains(secret))
        #expect(!text.contains(configuration.fingerprint))
        #expect(text.contains("fingerprint: " + String(configuration.fingerprint.prefix(8)) + "\n"))
        #expect(text.contains("host: health.example.test\n"))
        #expect(!text.contains("token=abc"))
        #expect(!text.contains("/api/v1"))
        #expect(text.contains("metrics.failure: transport: Server unavailable"))
        #expect(text.contains("HTTP 500"))
        #expect(text.contains("version: 1.2"))
        #expect(!text.contains("revision:"))
    }

    @Test func reportHandlesMissingConfigurationStateAndJournal() {
        let unconfigured = DiagnosticsInput(generatedAt: start, app: app(),
                                            server: .init(configurationIssue: "not configured"),
                                            syncState: nil, history: [], sleep: nil, push: nil)
        let text = DiagnosticsReportBuilder.plainText(unconfigured)
        #expect(text.contains("configuration: not configured"))
        #expect(text.contains("state: unavailable"))
        #expect(text.contains("writer: no sync configuration"))
        #expect(!text.contains("[Sync history]"))
        #expect(!text.contains("[Push]"))

        let peek = SleepCandidateJournal.Peek(partition: String(repeating: "a", count: 64), fileExists: false,
                                              ledger: nil, decodeFailed: false, markerConfirmed: nil)
        let missing = DiagnosticsInput(generatedAt: start, app: app(), server: .init(),
                                       syncState: nil, history: [],
                                       sleep: .init(uploadEnabled: false, profileID: nil, peek: peek), push: nil)
        let sleepText = DiagnosticsReportBuilder.plainText(missing)
        #expect(sleepText.contains("journal file: missing"))
        #expect(sleepText.contains("enrollment marker: unknown"))
        #expect(sleepText.contains("partition: aaaaaaaaaaaa\n"))
        #expect(sleepText.contains("upload enabled: no"))
        #expect(!sleepText.contains("nights:"))
    }

    @Test func historyIsLimitedToTheNewestEntries() {
        let entries = (0..<15).map { SyncEntry(date: start.addingTimeInterval(Double($0) * 60), points: $0, success: true, error: nil) }
        let input = DiagnosticsInput(generatedAt: start, app: app(), server: .init(), syncState: nil,
                                     history: entries, sleep: nil, push: nil)
        let history = DiagnosticsReportBuilder.sections(input).first { $0.title == "Sync history" }
        #expect(history?.rows.count == DiagnosticsReportBuilder.historyLimit)
        #expect(history?.rows.first?.value == "ok, 14 points")
    }

    @Test func reportTellsWhatStartedTheSyncs() {
        var input = DiagnosticsInput(generatedAt: start, app: app(), server: .init(), syncState: nil,
                                     history: [], sleep: nil, push: nil)
        #expect(DiagnosticsReportBuilder.plainText(input).contains("[Apple Watch]\nlast request for readings: —\n"))
        input.watchRequest = .init(askedAt: start)
        #expect(DiagnosticsReportBuilder.plainText(input).contains("result: not finished"))
        input.watchRequest = .init(askedAt: start, endedAt: start, result: .accepted)
        input.backgroundEvents = [.init(id: UUID(), date: start, kind: .watchWake),
                                  .init(id: UUID(), date: start, kind: .accepted),
                                  .init(id: UUID(), date: start, kind: .accepted)]
        let text = DiagnosticsReportBuilder.plainText(input)
        let date = DiagnosticsReportBuilder.date(start)
        #expect(text.contains("last request for readings: \(date)\nresult: accepted\nfinished: \(date)\n"))
        #expect(text.contains("[Background events]\n\(date): accepted x2\n\(date): watchWake\n"))
        #expect(!DiagnosticsReportBuilder.sections(input).contains { $0.title == "Background events" })
    }

    // MARK: - Journal peek

    @Test func peekCreatesNeitherFileNorMarker() {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var calls: [Bool] = []
        let journal = SleepCandidateJournal(directory: dir) { _, _, create in
            calls.append(create)
            return false
        }
        let configuration = config()
        let writer = SleepCandidateAuthorization.automatic(for: configuration, now: start)
        let peek = journal.peek(endpoint: configuration.endpoint, authorization: writer)
        #expect(!peek.fileExists)
        #expect(peek.ledger == nil)
        #expect(peek.markerConfirmed == false)
        #expect(calls == [false])
        #expect(!FileManager.default.fileExists(atPath: dir.path(percentEncoded: false)))
    }

    @Test func peekReadsAnExistingJournalWithoutChangingIt() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var markers: [String: UUID] = [:]
        let journal = SleepCandidateJournal(directory: dir) { partition, enrollment, create in
            if create {
                guard markers[partition] == nil else { return false }
                markers[partition] = enrollment
                return true
            }
            return markers[partition] == enrollment
        }
        let configuration = config()
        let writer = SleepCandidateAuthorization.automatic(for: configuration, now: start)
        var ledger = try journal.load(endpoint: configuration.endpoint, authorization: writer)
        ledger.review.ambiguousSource = 2
        ledger.review.rejectedSources = ["com.example.ring (no device id)", "com.example.watch (several devices)"]
        ledger.review.reviewedAt = start
        try journal.save(ledger, endpoint: configuration.endpoint, authorization: writer)
        let file = dir.appending(path: SleepCandidateJournal.partition(configuration.endpoint, writer.profileID) + ".json")
        let before = try Data(contentsOf: file)
        let markersBefore = markers

        let peek = journal.peek(endpoint: configuration.endpoint, authorization: writer)
        #expect(peek.fileExists)
        #expect(!peek.decodeFailed)
        #expect(peek.markerConfirmed == true)
        #expect(peek.ledger?.review.ambiguousSource == 2)
        #expect(try Data(contentsOf: file) == before)
        #expect(markers == markersBefore)

        let input = DiagnosticsInput(generatedAt: start, app: app(), server: .init(), syncState: nil, history: [],
                                     sleep: .init(uploadEnabled: true, profileID: writer.profileID, peek: peek),
                                     push: nil)
        let text = DiagnosticsReportBuilder.plainText(input)
        #expect(text.contains("review.ambiguousSource: 2"))
        #expect(text.contains("review.rejected[0]: com.example.ring (no device id)"))
        #expect(text.contains("review.rejected[1]: com.example.watch (several devices)"))
        #expect(text.contains("journal file: present"))
        #expect(text.contains("enrollment marker: confirmed"))
    }

    @Test func reviewWithoutTimestampStillDecodes() throws {
        let legacy = #"{"unknownZone":1,"incomplete":0,"ambiguousSource":3,"oversized":0,"retainedNights":[]}"#
        let review = try JSONDecoder().decode(SleepCandidateLedger.Review.self, from: Data(legacy.utf8))
        #expect(review.ambiguousSource == 3)
        #expect(review.reviewedAt == nil)
        #expect(review.rejectedSources == nil)
    }

    @Test func captureSortsAndCapsRejectedSources() {
        let names = (0..<12).reversed().map { "com.example.app\(String(format: "%02d", $0)) (no device id)" }
        let capture = SleepCandidateCapture(queryStart: start, queryEnd: start.addingTimeInterval(3600), samples: [],
                                            ambiguousSourceCount: names.count, rejectedSources: names)
        #expect(capture.ambiguousSourceCount == 12)
        #expect(capture.rejectedSources.count == SleepCandidateCapture.maximumRejectedSources)
        #expect(capture.rejectedSources.first == "com.example.app00 (no device id)")
        #expect(capture.rejectedSources == capture.rejectedSources.sorted())
    }
}
