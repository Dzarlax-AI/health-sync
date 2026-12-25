import Foundation
import Testing
@testable import health_sync

@MainActor
struct DashboardErrorTests {
    private func kind(_ error: Error) -> DashboardError.Kind? { DashboardError.make(error)?.kind }

    @Test func authFailuresPointToSettingsWithoutLeakingTheBody() throws {
        for code in [401, 403] {
            let mapped = try #require(DashboardError.make(ServerError.http(code, "<html><body>Forbidden</body></html>")))
            #expect(mapped.kind == .unauthorized)
            #expect(mapped.message == String(localized: "The server no longer accepts this sign-in. Sign in again in Settings."))
            #expect(mapped.detail == "HTTP \(code)")
        }
        #expect(kind(ServerError.redirected(to: "https://login.example")) == .unauthorized)
    }

    @Test func offlineAndTimeoutMapToNoConnection() {
        for code in [URLError.Code.notConnectedToInternet, .timedOut, .networkConnectionLost] {
            #expect(kind(URLError(code)) == .offline)
        }
        #expect(kind(ServerError.http(408, nil)) == .offline)
        #expect(kind(URLError(.cannotFindHost)) == .unreachable)
    }

    @Test func serverErrorsMapToUnavailableWithPlainTextDetailOnly() throws {
        #expect(kind(ServerError.http(503, nil)) == .serverUnavailable)
        #expect(kind(ServerError.http(500, "oops")) == .serverUnavailable)
        #expect(DashboardError.make(ServerError.http(500, "oops"))?.detail == "HTTP 500: oops")
        let long = String(repeating: "x", count: 500)
        let detail = try #require(DashboardError.make(ServerError.http(502, long))?.detail)
        #expect(detail.count < 200)
    }

    @Test func unexpectedContentIsNeverShownAsABody() throws {
        let html = ServerError.unexpectedContentType("text/html", sample: "<!doctype html><html>login</html>")
        let mapped = try #require(DashboardError.make(html))
        #expect(mapped.kind == .unexpectedResponse)
        #expect(mapped.detail?.contains("<") != true)
        #expect(kind(ServerError.decode("missing key", sample: "<html>")) == .unexpectedResponse)
        #expect(kind(ServerError.http(404, nil)) == .unexpectedResponse)
        #expect(kind(ServerError.http(0, "no HTTP response")) == .unexpectedResponse)
        #expect(kind(DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "x"))) == .unexpectedResponse)
    }

    @Test func configurationErrorsKeepTheirOwnKinds() {
        #expect(kind(ServerError.missingConfig) == .missingConfig)
        #expect(kind(ServerError.invalidURL) == .invalidURL)
        #expect(kind(ServerError.configurationChanged) == .configurationChanged)
    }

    @Test func quietFailuresNeedVisibleDataAndATemporaryCause() {
        for error in [URLError(.timedOut), ServerError.http(408, nil), ServerError.http(429, nil),
                      ServerError.http(503, nil), ServerError.http(404, "404 page not found\n")] as [Error] {
            #expect(!DashboardError.shouldPublish(error, quiet: true, hasData: true))
            #expect(DashboardError.shouldPublish(error, quiet: true, hasData: false))
            #expect(DashboardError.shouldPublish(error, quiet: false, hasData: true))
        }
        for error in [ServerError.http(401, nil), .http(403, nil), .http(404, #"{"error":"unknown screen key"}"#), .missingConfig, .decode("invalid", sample: "")] {
            #expect(DashboardError.shouldPublish(error, quiet: true, hasData: true))
            #expect(DashboardError.shouldPublish(error, quiet: true, hasData: false))
        }
        #expect(!DashboardError.shouldPublish(URLError(.cancelled), quiet: true, hasData: false))
    }

    @Test func cancellationIsNotAnError() {
        #expect(DashboardError.make(CancellationError()) == nil)
        #expect(DashboardError.make(URLError(.cancelled)) == nil)
        #expect(DashboardError.make(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)) == nil)
        #expect(DashboardError.isCancellation(CancellationError()))
        #expect(!DashboardError.isCancellation(URLError(.timedOut)))
    }

    @Test func detailStripsMarkupAndTruncates() {
        #expect(DashboardError.sanitized("<html>x</html>") == nil)
        #expect(DashboardError.sanitized("   ") == nil)
        #expect(DashboardError.sanitized("line one\nline two") == "line one line two")
    }

    @Test func cancelledMetricLoadLeavesNoErrorAndNoSpinner() async throws {
        let window = try #require(MetricDateWindow.ending(at: "2026-11-09", days: 7))
        for thrown in [CancellationError() as Error, URLError(.cancelled)] {
            let controller = MetricDetailController(data: { _, _, _ in throw thrown },
                                                    range: { _ in throw thrown },
                                                    context: { "account" })
            await controller.load(metric: "steps", window: window)
            #expect(controller.loadError == nil)
            #expect(!controller.isLoading)
        }
    }

    @Test func failedMetricLoadUsesTheUserFacingMessage() async throws {
        let window = try #require(MetricDateWindow.ending(at: "2026-11-09", days: 7))
        let controller = MetricDetailController(data: { _, _, _ in throw ServerError.http(503, "<html>down</html>") },
                                                range: { _ in throw URLError(.timedOut) },
                                                context: { "account" })
        await controller.load(metric: "steps", window: window)
        #expect(controller.loadError?.kind == .serverUnavailable)
        #expect(controller.loadError?.detail == "HTTP 503")
    }
}

@MainActor
struct LenientArrayDecodingTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    @Test func sectionResponseAcceptsNullAndMissingLists() throws {
        let nulls = try decode(SectionResponse.self,
            #"{"key":"cardio","title":"Cardio","summary":"","details":null,"charts":null,"explains":null}"#)
        #expect(nulls.details.isEmpty && nulls.charts.isEmpty && nulls.explains.isEmpty)
        let missing = try decode(SectionResponse.self, #"{"key":"cardio","title":"Cardio","summary":"s"}"#)
        #expect(missing.details.isEmpty && missing.charts.isEmpty && missing.explains.isEmpty)
        let full = try decode(SectionResponse.self, #"""
            {"key":"k","title":"t","summary":"s",
             "details":[{"label":"RHR","value":"52"}],
             "charts":[{"metric":"hrv","label":"HRV"}],
             "explains":[{"title":"a","body":"b"}]}
            """#)
        #expect(full.details.count == 1 && full.charts.count == 1 && full.explains.count == 1)
    }

    @Test func malformedListStillFails() {
        #expect(throws: DecodingError.self) {
            try decode(SectionResponse.self, #"{"key":"k","title":"t","summary":"s","details":"nope"}"#)
        }
    }

    @Test func readinessHistoryAcceptsNullPoints() throws {
        #expect(try decode(ReadinessHistoryResponse.self, #"{"points":null}"#).points.isEmpty)
        #expect(try decode(ReadinessHistoryResponse.self, #"{}"#).points.isEmpty)
        let ok = try decode(ReadinessHistoryResponse.self, #"{"points":[{"date":"2026-11-09","score":71}]}"#)
        #expect(ok.points.first?.score == 71)
    }

    @Test func sourceDataPointsAcceptsNullPoints() throws {
        let group = try decode(SourceDataPoints.self, #"{"source":"Watch","points":null}"#)
        #expect(group.source == "Watch" && group.points.isEmpty)
        let ok = try decode(SourceDataPoints.self, #"{"source":"Watch","points":[{"date":"2026-11-09","qty":7.5}]}"#)
        #expect(ok.points.first?.qty == 7.5)
    }

    @Test func insightEvidenceIDsAcceptNull() throws {
        let insight = try decode(TodayInsight.self, #"""
            {"state":"ready","title":"t","observation":"o","meaning":"m","next_step":null,
             "evidence_ids":null,"fallback":false}
            """#)
        #expect(insight.evidenceIDs.isEmpty)
        let change = try decode(TodayInsightChange.self, #"""
            {"id":"c","domain":"sleep","severity":"info","title":"t","detail":"d","evidence_ids":null,
             "destination":{"kind":"section","id":"sleep"}}
            """#)
        #expect(change.evidenceIDs.isEmpty)
        let withIDs = try decode(TodayInsightChange.self, #"""
            {"id":"c","domain":"sleep","severity":"info","title":"t","detail":"d","evidence_ids":["e1"],
             "destination":{"kind":"section","id":"sleep"}}
            """#)
        #expect(withIDs.evidenceIDs == ["e1"])
    }
}
