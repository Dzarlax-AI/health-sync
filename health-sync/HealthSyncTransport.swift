import Foundation

/// Strict writer for the ingest endpoints. Dashboard reads keep using
/// `ServerClient`; uploads need stronger acknowledgement validation before a
/// local checkpoint can advance.
final class URLSessionSyncTransport: @unchecked Sendable, SyncTransport, SleepCandidateUploading, SyncRequestExporting {
    private let session: URLSession
    /// Names the sender when it is not the app itself.
    private let automationName: String?
    /// Asked right before every upload leaves, after all waiting.
    private let mayUpload: @Sendable () -> Bool

    init(session: URLSession? = nil, automationName: String? = nil, mayUpload: @escaping @Sendable () -> Bool = { true }) {
        self.automationName = automationName
        self.mayUpload = mayUpload
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.httpAdditionalHeaders = ["Accept": "application/json"]
            self.session = URLSession(configuration: config,
                                      delegate: NoRedirectDelegate(),
                                      delegateQueue: nil)
        }
    }

    func uploadMetrics(_ payload: HealthPayload,
                       configuration: SyncConfiguration,
                       session: SyncUploadSession? = nil) async throws -> TransportReceipt {
        let request = try await metricsRequest(payload, configuration: configuration, session: session)
        return try Self.metricsReceipt(try await send(request).object)
    }

    private static func metricsReceipt(_ object: JSONObject) throws -> TransportReceipt {
        guard object.string("status") == "ok", !object.hasMeaningfulError,
              let id = object.validID else {
            throw SyncTransportError.invalidAcknowledgement
        }
        return TransportReceipt(id: id, syncKind: object.string("sync_kind"),
                                sleepPackage: object.sleepPackage)
    }

    func sendPreparedMetrics(_ request: ExportedSyncRequest,
                             configuration: SyncConfiguration) async throws -> TransportReceipt {
        try Self.metricsReceipt(try await send(preparedRequest(request, configuration: configuration)).object)
    }

    func sendPreparedWorkouts(_ request: ExportedSyncRequest, expected: Int,
                              configuration: SyncConfiguration) async throws -> WorkoutTransportReceipt {
        try Self.workoutsReceipt(try await send(preparedRequest(request, configuration: configuration)).object,
                                 expected: expected)
    }

    /// The saved request on the wire: its exact path, contract headers and
    /// body, plus the API key of the current configuration.
    private func preparedRequest(_ prepared: ExportedSyncRequest, configuration: SyncConfiguration) throws -> URLRequest {
        guard var components = URLComponents(url: configuration.endpoint, resolvingAgainstBaseURL: false) else {
            throw SyncTransportError.configuration
        }
        components.path = prepared.path
        guard let url = components.url else { throw SyncTransportError.configuration }
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.httpMethod = prepared.method
        request.httpBody = prepared.body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in ExportedSyncRequest.exportable(prepared.headers) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue(configuration.apiKey, forHTTPHeaderField: "X-API-Key")
        return request
    }

    func exportMetricsRequest(_ payload: HealthPayload, configuration: SyncConfiguration,
                              session: SyncUploadSession?) async throws -> ExportedSyncRequest {
        let request = try await metricsRequest(payload, configuration: configuration, session: session)
        return Self.exported(request)
    }

    func exportWorkoutsRequest(_ payload: WorkoutsPayload, configuration: SyncConfiguration) throws -> ExportedSyncRequest {
        try Self.exported(postRequest(path: "/health/workouts", body: Self.workoutsBody(payload),
                                      configuration: configuration, session: nil, metricsContract: nil))
    }

    private static func exported(_ request: URLRequest) -> ExportedSyncRequest {
        ExportedSyncRequest(method: request.httpMethod ?? "POST", path: request.url?.path ?? "",
                            headers: ExportedSyncRequest.exportable(request.allHTTPHeaderFields ?? [:]),
                            body: request.httpBody ?? Data())
    }

    /// Sorted keys: a resent history workouts chunk is byte-identical.
    private static func workoutsBody(_ payload: WorkoutsPayload) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(payload)
    }

    /// The one builder of the metrics upload, shared by the upload and the
    /// debug export so the stand replays exactly what the app sends.
    private func metricsRequest(_ payload: HealthPayload, configuration: SyncConfiguration,
                                session: SyncUploadSession?) async throws -> URLRequest {
        guard !ViewerMode.isRequired else { throw SyncTransportError.cancelled }
        let version2 = try await probe(configuration: configuration)
        let encoder = JSONEncoder()
        // JSONEncoder does not keep key order; sorted keys make a repeated
        // history chunk byte-identical, as the stand protocol requires.
        encoder.outputFormatting = .sortedKeys
        encoder.userInfo[healthMetricsContractCodingKey] = version2
        return try postRequest(path: "/health", body: encoder.encode(payload), configuration: configuration,
                               session: session, metricsContract: version2 ? "2" : nil)
    }

    func uploadSleepCandidates(_ packet: SleepCandidatePacket,
                               configuration: SyncConfiguration) async throws -> TransportReceipt {
        let response = try await postResponse(path: "/health", body: packet.body, configuration: configuration)
        guard response.object.string("status") == "ok", !response.object.hasMeaningfulError,
              let id = response.object.validID else {
            throw SyncTransportError.invalidAcknowledgement
        }
        let headers = response.http
        guard let ack = headers.value(forHTTPHeaderField: "X-Health-Sleep-Candidates-Ack") else {
            throw SleepCandidateAcknowledgementError.missing
        }
        guard ack == packet.id else { throw SleepCandidateAcknowledgementError.mismatched }
        return TransportReceipt(id: id)
    }

    func uploadWorkouts(_ payload: WorkoutsPayload,
                        configuration: SyncConfiguration) async throws -> WorkoutTransportReceipt {
        let data = try Self.workoutsBody(payload)
        let object = try await post(path: "/health/workouts", body: data, configuration: configuration)
        return try Self.workoutsReceipt(object, expected: payload.data.workouts.count)
    }

    private static func workoutsReceipt(_ object: JSONObject, expected: Int) throws -> WorkoutTransportReceipt {
        guard object.string("status") == "ok", !object.hasMeaningfulError,
              let id = object.validID else {
            throw SyncTransportError.invalidAcknowledgement
        }
        guard let ingested = object.int("ingested"), let failed = object.int("failed") else {
            throw SyncTransportError.invalidAcknowledgement
        }
        guard failed == 0, ingested == expected else {
            throw SyncTransportError.partialAcknowledgement
        }
        return WorkoutTransportReceipt(id: id, ingested: ingested, failed: failed)
    }

    /// A deliberate, user-initiated configuration probe. The normal sync path
    /// never uses it as a substitute for a strict upload acknowledgement.
    func validate(configuration: SyncConfiguration) async throws {
        _ = try await probe(configuration: configuration)
    }

    /// Probe the authenticated read route before selecting the upload format.
    private func probe(configuration: SyncConfiguration) async throws -> Bool {
        var request = try makeRequest(path: "/health", configuration: configuration)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("2", forHTTPHeaderField: healthMetricsContractHeader)
        let (data, response) = try await data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SyncTransportError.network }
        guard !(300..<400).contains(http.statusCode) else { throw SyncTransportError.redirected }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 { throw SyncTransportError.unauthorized }
            throw SyncTransportError.http(status: http.statusCode,
                                          retryAfter: retryAfter(from: http))
        }
        guard isJSON(http), let raw = try? JSONSerialization.jsonObject(with: data),
              let object = raw as? [String: Any], JSONObject(object).string("status") == "ok",
              !JSONObject(object).hasMeaningfulError else {
            throw SyncTransportError.invalidAcknowledgement
        }
        return http.value(forHTTPHeaderField: healthMetricsContractHeader) == "2"
    }

    private func post(path: String, body: Data, configuration: SyncConfiguration,
                      session: SyncUploadSession? = nil) async throws -> JSONObject {
        try await postResponse(path: path, body: body, configuration: configuration, session: session).object
    }

    private func postResponse(path: String, body: Data, configuration: SyncConfiguration,
                              session: SyncUploadSession? = nil,
                              metricsContract: String? = nil) async throws -> (object: JSONObject, http: HTTPURLResponse) {
        try await send(postRequest(path: path, body: body, configuration: configuration,
                                   session: session, metricsContract: metricsContract))
    }

    private func postRequest(path: String, body: Data, configuration: SyncConfiguration,
                             session: SyncUploadSession?, metricsContract: String?) throws -> URLRequest {
        var request = try makeRequest(path: path, configuration: configuration)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(metricsContract, forHTTPHeaderField: healthMetricsContractHeader)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(automationName, forHTTPHeaderField: "automation-name")
        if let session {
            request.setValue(session.id, forHTTPHeaderField: "X-Sync-Session")
            request.setValue(String(session.total), forHTTPHeaderField: "X-Sync-Session-Total")
            if let chunk = session.chunk {
                request.setValue(String(chunk), forHTTPHeaderField: "X-Sync-Chunk")
            }
            if let kind = session.kind {
                request.setValue(kind, forHTTPHeaderField: "X-Sync-Kind")
            }
        }
        return request
    }

    private func send(_ request: URLRequest) async throws -> (object: JSONObject, http: HTTPURLResponse) {
        // Every upload ends here, so a run that started before view only was
        // turned on stops too. Cancelled keeps its data pending for later.
        guard ViewerMode.allows(method: request.httpMethod), mayUpload() else { throw SyncTransportError.cancelled }
        let (data, response) = try await data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SyncTransportError.network }
        guard !(300..<400).contains(http.statusCode) else { throw SyncTransportError.redirected }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 { throw SyncTransportError.unauthorized }
            throw SyncTransportError.http(status: http.statusCode,
                                          retryAfter: retryAfter(from: http))
        }
        guard isJSON(http) else { throw SyncTransportError.invalidAcknowledgement }
        guard let raw = try? JSONSerialization.jsonObject(with: data),
              let object = raw as? [String: Any] else {
            throw SyncTransportError.invalidAcknowledgement
        }
        return (JSONObject(object), http)
    }

    private func makeRequest(path: String, configuration: SyncConfiguration) throws -> URLRequest {
        guard var components = URLComponents(url: configuration.endpoint,
                                             resolvingAgainstBaseURL: false) else {
            throw SyncTransportError.configuration
        }
        components.path = (components.path == "/" ? "" : components.path) + path
        guard let url = components.url else { throw SyncTransportError.configuration }
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(configuration.apiKey, forHTTPHeaderField: "X-API-Key")
        return request
    }

    private func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch is CancellationError {
            throw SyncTransportError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw SyncTransportError.cancelled
        } catch {
            throw SyncTransportError.network
        }
    }

    private func retryAfter(from response: HTTPURLResponse) -> Date? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces) else {
            return nil
        }
        if let seconds = TimeInterval(raw), seconds >= 0 { return Date().addingTimeInterval(seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        return formatter.date(from: raw)
    }

    private func isJSON(_ response: HTTPURLResponse) -> Bool {
        response.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("json") == true
    }
}

private struct JSONObject {
    let values: [String: Any]

    init(_ values: [String: Any]) { self.values = values }

    func string(_ key: String) -> String? { values[key] as? String }

    /// Lenient `sleep_package`: anything malformed becomes nil or empty.
    var sleepPackage: SleepPackageReceipt? {
        guard let raw = values["sleep_package"] as? [String: Any] else { return nil }
        func strings(_ key: String) -> [String]? { (raw[key] as? [Any])?.compactMap { $0 as? String } }
        return SleepPackageReceipt(status: (raw["status"] as? String).flatMap(SleepPackageReceipt.Status.init),
                                   dates: strings("dates") ?? [], rejectedDates: strings("rejected_dates"),
                                   reason: raw["reason"] as? String)
    }

    func int(_ key: String) -> Int? {
        guard let number = values[key] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let decimal = NSDecimalNumber(decimal: number.decimalValue)
        let whole = decimal.rounding(accordingToBehavior: NSDecimalNumberHandler(
            roundingMode: .plain, scale: 0, raiseOnExactness: false,
            raiseOnOverflow: false, raiseOnUnderflow: false, raiseOnDivideByZero: false
        ))
        guard decimal.compare(whole) == .orderedSame,
              decimal.compare(NSDecimalNumber(value: Int.max)) != .orderedDescending,
              decimal.compare(NSDecimalNumber(value: Int.min)) != .orderedAscending else { return nil }
        return decimal.intValue
    }

    var validID: Int64? {
        guard let number = values["id"] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let decimal = number.decimalValue
        let integer = NSDecimalNumber(decimal: decimal)
        let whole = integer.rounding(accordingToBehavior: NSDecimalNumberHandler(
            roundingMode: .plain, scale: 0, raiseOnExactness: false,
            raiseOnOverflow: false, raiseOnUnderflow: false, raiseOnDivideByZero: false
        ))
        guard integer != .notANumber,
              integer.compare(NSDecimalNumber(value: 0)) == .orderedDescending,
              integer.compare(whole) == .orderedSame,
              integer.compare(NSDecimalNumber(value: Int64.max)) != .orderedDescending else { return nil }
        return integer.int64Value
    }

    var hasMeaningfulError: Bool {
        guard let value = values["error"], !(value is NSNull) else { return false }
        if let string = value as? String { return !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return true
    }
}

/// We don't want URLSession to silently follow `302 → /login` (HTML page) on
/// auth failure — that turns "you're not logged in" into "decode error" by the
/// time we read the body. Returning nil from this delegate aborts the redirect
/// and surfaces the original 302 to the caller.
final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
