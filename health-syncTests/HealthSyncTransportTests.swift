@preconcurrency import Foundation
import Testing
import UIKit
@testable import health_sync

@Suite(.serialized, PhoneDevice())
@MainActor
struct HealthSyncTransportTests {
    @Test func sleepCandidateTransportRequiresBothReceiptsAndSendsOnlyCandidateBytes() async throws {
        let packet = try syntheticSleepCandidatePacket()
        let header = "X-Health-Sleep-Candidates-Ack"
        let ok = Data(#"{"status":"ok","id":123}"#.utf8)
        let transport = makeTransport()
        defer { StubURLProtocol.reset() }
        StubURLProtocol.set(status: 200, headers: ["Content-Type": "application/json"], body: ok)
        await #expect(throws: SleepCandidateAcknowledgementError.missing) {
            try await transport.uploadSleepCandidates(packet, configuration: testConfiguration())
        }
        StubURLProtocol.set(status: 200, headers: ["Content-Type": "application/json", header: packet.id.uppercased()], body: ok)
        await #expect(throws: SleepCandidateAcknowledgementError.mismatched) {
            try await transport.uploadSleepCandidates(packet, configuration: testConfiguration())
        }
        StubURLProtocol.set(status: 200, headers: ["Content-Type": "application/json", header: packet.id],
                            body: Data(#"{"status":"ok","id":true}"#.utf8))
        await #expect(throws: SyncTransportError.invalidAcknowledgement) {
            try await transport.uploadSleepCandidates(packet, configuration: testConfiguration())
        }
        StubURLProtocol.set(status: 200, headers: ["Content-Type": "application/json", header: packet.id], body: ok)
        #expect(try await transport.uploadSleepCandidates(packet, configuration: testConfiguration()) == .init(id: 123))
        let request = try #require(StubURLProtocol.lastRequest())
        #expect(request.url?.path == "/health")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "X-Sync-Session") == nil)
        #expect(request.value(forHTTPHeaderField: "X-Sync-Session-Total") == nil)
        let wire = try #require(JSONSerialization.jsonObject(with: packet.body) as? [String: [String: Any]])
        let payload = try #require(wire["data"])
        #expect(Set(payload.keys) == ["metrics", "sleep_candidates_v1"])
        #expect((payload["metrics"] as? [String]) == [])
    }

    @Test(arguments: [false, true])
    func metricsProbesBeforeSelectingUploadContract(confirmsV2: Bool) async throws {
        let header = "X-Health-Metrics-Contract"
        var headers = ["Content-Type": "application/json"]
        if confirmsV2 { headers[header] = "2" }
        StubURLProtocol.set(status: 200, headers: headers, body: Data(#"{"status":"ok","id":123}"#.utf8))
        defer { StubURLProtocol.reset() }
        let payload = metricPayload()
        let receipt = try await makeTransport().uploadMetrics(payload, configuration: testConfiguration())
        #expect(receipt.id == 123)
        let requests = StubURLProtocol.requests()
        #expect(requests.map(\.httpMethod) == ["GET", "POST"])
        #expect(requests.map { $0.url?.path } == ["/health", "/health"])
        #expect(requests.map { $0.value(forHTTPHeaderField: header) } == ["2", confirmsV2 ? "2" : nil])

        let encoder = JSONEncoder()
        encoder.userInfo[healthMetricsContractCodingKey] = confirmsV2
        let wire = try #require(JSONSerialization.jsonObject(with: encoder.encode(payload)) as? [String: [String: [[String: Any]]]])
        let metric = try #require(wire["data"]?["metrics"]?.first)
        #expect(metric["grain"] as? String == (confirmsV2 ? "sample_start" : nil))
    }

    @Test func aPermissionTakenBackStopsTheUploadAtTheLastMoment() async throws {
        StubURLProtocol.set(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"status":"ok","id":123}"#.utf8))
        defer { StubURLProtocol.reset() }
        await #expect(throws: SyncTransportError.cancelled) {
            try await makeTransport(mayUpload: { false }).uploadMetrics(metricPayload(), configuration: testConfiguration())
        }
        #expect(!StubURLProtocol.requests().contains { $0.httpMethod == "POST" })
    }

    @Test func onlyTheWidgetNamesItselfInAnUpload() async throws {
        StubURLProtocol.set(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"status":"ok","id":123}"#.utf8))
        defer { StubURLProtocol.reset() }
        _ = try await makeTransport().uploadMetrics(metricPayload(), configuration: testConfiguration())
        _ = try await makeTransport(automationName: "widget").uploadMetrics(metricPayload(), configuration: testConfiguration())
        #expect(StubURLProtocol.requests().filter { $0.httpMethod == "POST" }
            .map { $0.value(forHTTPHeaderField: "automation-name") } == [nil, "widget"])
    }

    @Test func metricsAcceptsStrictNumericAcknowledgement() async throws {
        StubURLProtocol.set(status: 200, headers: ["Content-Type": "application/json"],
                            body: Data(#"{"status":"ok","id":123}"#.utf8))
        defer { StubURLProtocol.reset() }

        let receipt = try await makeTransport().uploadMetrics(
            HealthPayload(metrics: [
                MetricData(name: "heart_rate", units: "bpm",
                           data: [.avg(date: "2026-01-01 00:00:00 +0000", value: 60, source: "Watch")])
            ]),
            configuration: testConfiguration()
        )

        #expect(receipt == TransportReceipt(id: 123))
    }

    @Test func metricsReceiptDecodesHistoryKindAndSleepPackageLeniently() async throws {
        defer { StubURLProtocol.reset() }
        func receipt(_ json: String) async throws -> TransportReceipt {
            StubURLProtocol.set(status: 200, headers: ["Content-Type": "application/json"], body: Data(json.utf8))
            return try await makeTransport().uploadMetrics(metricPayload(), configuration: testConfiguration())
        }
        let full = try await receipt(#"{"status":"ok","id":7,"sync_kind":"history","sleep_package":{"status":"partial","dates":["2026-01-01","2026-01-02"],"rejected_dates":["2026-01-02"],"reason":"overlap"}}"#)
        #expect(full.syncKind == "history")
        #expect(full.sleepPackage == SleepPackageReceipt(status: .partial, dates: ["2026-01-01", "2026-01-02"],
                                                         rejectedDates: ["2026-01-02"], reason: "overlap"))
        #expect(full.sleepPackage?.notStoredDates == ["2026-01-02"])
        let rejected = try await receipt(#"{"status":"ok","id":7,"sleep_package":{"status":"rejected","dates":["2026-01-01"]}}"#)
        #expect(rejected.syncKind == nil)
        #expect(rejected.sleepPackage?.notStoredDates == ["2026-01-01"])
        let accepted = try await receipt(#"{"status":"ok","id":7,"sleep_package":{"status":"accepted","dates":["2026-01-01"]}}"#)
        #expect(accepted.sleepPackage?.notStoredDates == [])
        let pending = try await receipt(#"{"status":"ok","id":7,"sleep_package":{"status":"pending","dates":["2026-01-01"]}}"#)
        #expect(pending.sleepPackage?.status == .pending)
        #expect(pending.sleepPackage?.notStoredDates == [])
        // Unknown status and wrong types are ignored, never a failed upload.
        let unknown = try await receipt(#"{"status":"ok","id":7,"sync_kind":5,"sleep_package":{"status":"later","dates":"x","rejected_dates":[1,"2026-01-03"]}}"#)
        #expect(unknown.syncKind == nil)
        #expect(unknown.sleepPackage == SleepPackageReceipt(status: nil, dates: [], rejectedDates: ["2026-01-03"], reason: nil))
        #expect(unknown.sleepPackage?.notStoredDates == [])
        #expect(try await receipt(#"{"status":"ok","id":7,"sleep_package":"bad"}"#) == TransportReceipt(id: 7))
    }

    @Test func metricsRejectsRedirectAcknowledgement() async throws {
        StubURLProtocol.set(status: 302,
                            headers: ["Content-Type": "application/json", "Location": "https://elsewhere.example"],
                            body: Data(#"{"status":"ok","id":123}"#.utf8))
        defer { StubURLProtocol.reset() }

        do {
            _ = try await makeTransport().uploadMetrics(
                HealthPayload(metrics: [
                    MetricData(name: "heart_rate", units: "bpm",
                               data: [.avg(date: "2026-01-01 00:00:00 +0000", value: 60, source: "Watch")])
                ]),
                configuration: testConfiguration()
            )
            Issue.record("A redirect must be rejected before acknowledgement parsing")
        } catch let error as SyncTransportError {
            #expect(error == .redirected)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func metricsRejectsHTMLWithSuccessfulHTTPStatus() async throws {
        StubURLProtocol.set(status: 200, headers: ["Content-Type": "text/html"],
                            body: Data("<html>ok</html>".utf8))
        defer { StubURLProtocol.reset() }

        do {
            _ = try await makeTransport().uploadMetrics(metricPayload(), configuration: testConfiguration())
            Issue.record("HTML must not be accepted as an upload acknowledgement")
        } catch let error as SyncTransportError {
            #expect(error == .invalidAcknowledgement)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func workoutsRejectFailedCountAndMeaningfulError() async throws {
        let payload = workoutPayload()
        let responses = [
            #"{"status":"ok","id":123,"ingested":0,"failed":1}"#,
            #"{"status":"ok","id":123,"ingested":1,"failed":0,"error":"rejected"}"#
        ]

        for (index, body) in responses.enumerated() {
            StubURLProtocol.set(status: 200, headers: ["Content-Type": "application/json"],
                                body: Data(body.utf8))
            do {
                _ = try await makeTransport().uploadWorkouts(payload, configuration: testConfiguration())
                Issue.record("Workout acknowledgement should be rejected: \(body)")
            } catch let error as SyncTransportError {
                let expected: SyncTransportError = index == 0 ? .partialAcknowledgement : .invalidAcknowledgement
                #expect(error == expected)
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
        StubURLProtocol.reset()
    }

    @Test func acknowledgementsRejectBooleanAndFractionalNumbers() async throws {
        let metricIDs = ["true", "1.5"]
        for id in metricIDs {
            StubURLProtocol.set(status: 200, headers: ["Content-Type": "application/json"],
                                body: Data(#"{"status":"ok","id":"PLACEHOLDER"}"#.replacingOccurrences(of: "\"PLACEHOLDER\"", with: id).utf8))
            do {
                _ = try await makeTransport().uploadMetrics(metricPayload(), configuration: testConfiguration())
                Issue.record("Metric id should be rejected: \(id)")
            } catch let error as SyncTransportError {
                #expect(error == .invalidAcknowledgement)
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }

        let workoutAcknowledgements = [
            #"{"status":"ok","id":true,"ingested":1,"failed":0}"#,
            #"{"status":"ok","id":1.5,"ingested":1,"failed":0}"#,
            #"{"status":"ok","id":123,"ingested":true,"failed":0}"#,
            #"{"status":"ok","id":123,"ingested":1.5,"failed":0}"#,
            #"{"status":"ok","id":123,"ingested":1,"failed":true}"#,
            #"{"status":"ok","id":123,"ingested":1,"failed":0.5}"#
        ]
        for body in workoutAcknowledgements {
            StubURLProtocol.set(status: 200, headers: ["Content-Type": "application/json"],
                                body: Data(body.utf8))
            do {
                _ = try await makeTransport().uploadWorkouts(workoutPayload(), configuration: testConfiguration())
                Issue.record("Workout acknowledgement should be rejected: \(body)")
            } catch let error as SyncTransportError {
                #expect(error == .invalidAcknowledgement)
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
        StubURLProtocol.reset()
    }

    @Test func retryAfter429IsPropagated() async throws {
        StubURLProtocol.set(status: 429,
                            headers: ["Content-Type": "application/json", "Retry-After": "12"],
                            body: Data(#"{"status":"error"}"#.utf8))
        defer { StubURLProtocol.reset() }
        let started = Date()

        do {
            _ = try await makeTransport().uploadMetrics(metricPayload(), configuration: testConfiguration())
            Issue.record("HTTP 429 must throw")
        } catch let error as SyncTransportError {
            guard case .http(let status, let retryAt) = error else {
                Issue.record("Unexpected transport error: \(error)")
                return
            }
            #expect(status == 429)
            #expect(retryAt != nil)
            if let retryAt {
                #expect(retryAt >= started.addingTimeInterval(10))
                #expect(retryAt <= Date().addingTimeInterval(14))
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    /// Plan §3.4 test 9: the debug export equals the upload's method, path,
    /// contract headers and body bytes, and never contains the API key.
    @Test func exportedHistoryRequestMatchesTheUploadByteForByte() async throws {
        StubURLProtocol.set(status: 200, headers: ["Content-Type": "application/json", "X-Health-Metrics-Contract": "2"],
                            body: Data(#"{"status":"ok","id":123}"#.utf8))
        defer { StubURLProtocol.reset() }
        let transport = makeTransport()
        let session = SyncUploadSession(id: "job-1", total: 26, chunk: 7, kind: "history")
        let exported = try await transport.exportMetricsRequest(metricPayload(), configuration: testConfiguration(),
                                                                session: session)
        _ = try await transport.uploadMetrics(metricPayload(), configuration: testConfiguration(), session: session)
        let post = try #require(StubURLProtocol.requests().last)
        #expect(post.httpMethod == exported.method)
        #expect(post.url?.path == exported.path)
        let body = try #require(post.httpBody ?? post.httpBodyStream.map(Self.read))
        #expect(body == exported.body)
        for (name, value) in exported.headers { #expect(post.value(forHTTPHeaderField: name) == value, "\(name)") }
        #expect(post.value(forHTTPHeaderField: "X-API-Key") == "test-key")
        #expect(!exported.headers.keys.contains { $0.lowercased() == "x-api-key" })
        #expect(exported.headers["X-Sync-Session"] == "job-1")
        #expect(exported.headers["X-Sync-Session-Total"] == "26")
        #expect(exported.headers["X-Sync-Chunk"] == "7")
        #expect(exported.headers["X-Sync-Kind"] == "history")
        #expect(exported.headers["X-Health-Metrics-Contract"] == "2")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try HistoryExportWriter.write([("0007-sleep", exported)], to: directory)
        #expect(try Data(contentsOf: directory.appendingPathComponent("0007-sleep.body.json")) == body)
        let meta = try Data(contentsOf: directory.appendingPathComponent("0007-sleep.request.json"))
        let object = try #require(JSONSerialization.jsonObject(with: meta) as? [String: String])
        #expect(object["method"] == "POST")
        #expect(object["path"] == "/health")
        #expect(object["header:X-Sync-Chunk"] == "7")
        #expect(!String(decoding: meta, as: UTF8.self).contains("test-key"))
    }

    @Test func exportedWorkoutsRequestMatchesTheUploadAndHasNoCredentials() async throws {
        StubURLProtocol.set(status: 200, headers: ["Content-Type": "application/json"],
                            body: Data(#"{"status":"ok","id":5,"ingested":1,"failed":0}"#.utf8))
        defer { StubURLProtocol.reset() }
        let transport = makeTransport()
        let payload = WorkoutsPayload(items: [WorkoutItem(
            id: "w1", name: "Walk", start: "2025-01-01 08:00:00 +0100", end: "2025-01-01 08:30:00 +0100",
            duration: 1800, isIndoor: false, location: "Outdoor", avgHeartRate: nil, maxHeartRate: nil,
            activeEnergyBurned: nil, intensity: nil, distance: nil, avgSpeed: nil, maxSpeed: nil, elevationUp: nil,
            temperature: nil, humidity: nil, heartRateData: [], stepCount: [])])
        let exported = try transport.exportWorkoutsRequest(payload, configuration: testConfiguration())
        _ = try await transport.uploadWorkouts(payload, configuration: testConfiguration())
        let post = try #require(StubURLProtocol.requests().last)
        #expect(exported.method == "POST" && exported.path == "/health/workouts")
        #expect(post.url?.path == exported.path)
        #expect(try #require(post.httpBody ?? post.httpBodyStream.map(Self.read)) == exported.body)
        #expect(post.value(forHTTPHeaderField: "X-API-Key") == "test-key")
        #expect(Set(exported.headers.keys) == ["Content-Type"])
        #expect(!String(decoding: exported.body, as: UTF8.self).contains("test-key"))
        // Only contract headers survive, whatever a transport adds.
        #expect(ExportedSyncRequest.exportable(["X-API-Key": "k", "Authorization": "Bearer k", "Cookie": "c",
                                                "X-Sync-Chunk": "1", "X-Health-Metrics-Contract": "2",
                                                "Content-Type": "application/json"])
                == ["X-Sync-Chunk": "1", "X-Health-Metrics-Contract": "2", "Content-Type": "application/json"])
    }

    @Test func regularUploadsCarryNoHistoryHeaders() async throws {
        StubURLProtocol.set(status: 200, headers: ["Content-Type": "application/json"],
                            body: Data(#"{"status":"ok","id":123}"#.utf8))
        defer { StubURLProtocol.reset() }
        _ = try await makeTransport().uploadMetrics(metricPayload(), configuration: testConfiguration(),
                                                    session: SyncUploadSession(id: "s", total: 2))
        let post = try #require(StubURLProtocol.requests().last)
        #expect(post.value(forHTTPHeaderField: "X-Sync-Session") == "s")
        #expect(post.value(forHTTPHeaderField: "X-Sync-Chunk") == nil)
        #expect(post.value(forHTTPHeaderField: "X-Sync-Kind") == nil)
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open(); defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    @Test func padRefusesUploadsBeforeAnyRequest() async throws {
        let transport = makeTransport()
        defer { StubURLProtocol.reset() }
        let packet = try syntheticSleepCandidatePacket()
        await ViewerMode.$deviceOverride.withValue(.pad) {
            await #expect(throws: SyncTransportError.cancelled) {
                try await transport.uploadMetrics(metricPayload(), configuration: testConfiguration())
            }
            await #expect(throws: SyncTransportError.cancelled) {
                try await transport.uploadWorkouts(workoutPayload(), configuration: testConfiguration())
            }
            await #expect(throws: SyncTransportError.cancelled) {
                try await transport.uploadSleepCandidates(packet, configuration: testConfiguration())
            }
            #expect(StubURLProtocol.requests().isEmpty)
        }
    }

    @Test func viewerModeBlocksUploadsButNotTheConnectionTest() async throws {
        let packet = try syntheticSleepCandidatePacket()
        let transport = makeTransport()
        defer { StubURLProtocol.reset() }
        StubURLProtocol.set(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"status":"ok","id":1}"#.utf8))
        try await ViewerMode.$override.withValue(true) {
            await #expect(throws: SyncTransportError.cancelled) {
                try await transport.uploadSleepCandidates(packet, configuration: testConfiguration())
            }
            #expect(StubURLProtocol.lastRequest() == nil)
            try await transport.validate(configuration: testConfiguration())
        }
        #expect(StubURLProtocol.lastRequest()?.httpMethod == "GET")
    }

    private func makeTransport(automationName: String? = nil, mayUpload: @escaping @Sendable () -> Bool = { true }) -> URLSessionSyncTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration,
                                 delegate: NoRedirectDelegate(),
                                 delegateQueue: nil)
        return URLSessionSyncTransport(session: session, automationName: automationName, mayUpload: mayUpload)
    }

    private func testConfiguration() -> SyncConfiguration {
        SyncConfiguration(
            endpoint: URL(string: "https://health.example.test")!,
            apiKey: "test-key",
            fingerprint: "test-fingerprint",
            metricGroups: [.vitals],
            workoutsEnabled: true,
            backgroundEnabled: false,
            syncOnLaunch: false,
            interval: 900,
            workoutHRTimeline: false
        )
    }

    private func metricPayload() -> HealthPayload {
        HealthPayload(metrics: [
            MetricData(name: "heart_rate", units: "bpm",
                       data: [.avg(date: "2026-01-01 00:00:00 +0000", value: 60, source: "Watch")])
        ])
    }

    private func workoutPayload() -> WorkoutsPayload {
        WorkoutsPayload(items: [
            WorkoutItem(id: "workout-1", name: "Walking",
                        start: "2026-01-01 00:00:00 +0000",
                        end: "2026-01-01 01:00:00 +0000",
                        duration: 3600, isIndoor: false, location: "Outdoor",
                        avgHeartRate: nil, maxHeartRate: nil,
                        activeEnergyBurned: nil, intensity: nil, distance: nil,
                        avgSpeed: nil, maxSpeed: nil, elevationUp: nil,
                        temperature: nil, humidity: nil,
                        heartRateData: [], stepCount: [])
        ])
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    private struct Response {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var response = Response(
        status: 500,
        headers: ["Content-Type": "application/json"],
        body: Data()
    )

    static func set(status: Int, headers: [String: String], body: Data) {
        lock.withLock {
            response = Response(status: status, headers: headers, body: body)
        }
    }

    nonisolated(unsafe) private static var history: [URLRequest] = []

    static func lastRequest() -> URLRequest? { lock.withLock { history.last } }

    static func requests() -> [URLRequest] { lock.withLock { history } }

    static func reset() {
        lock.withLock { history.removeAll() }
        set(status: 500, headers: ["Content-Type": "application/json"], body: Data())
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let value = Self.lock.withLock {
            Self.history.append(request)
            return Self.response
        }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url,
                                              statusCode: value.status,
                                              httpVersion: "HTTP/1.1",
                                              headerFields: value.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: value.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
