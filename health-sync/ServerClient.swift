import Foundation

// MARK: - Errors

enum ServerError: LocalizedError {
    case missingConfig
    case invalidURL
    case http(Int, String?)
    case redirected(to: String)
    case configurationChanged
    case viewerOnly
    case unexpectedContentType(String, sample: String)
    case decode(String, sample: String)

    /// Strings interpolated through `String(localized:)` so each variant is
    /// a catalog key the user sees in their iOS locale. Format placeholders
    /// (`%lld`, `%@`) are inferred from the typed interpolation.
    var errorDescription: String? {
        switch self {
        case .missingConfig:
            return String(localized: "Server URL or API key is not configured")
        case .invalidURL:
            return String(localized: "Invalid server URL")
        case .http(let c, let body):
            // Never surface an HTML error page; it is noise to the user.
            if let body, let safe = DashboardError.sanitized(body) { return String(localized: "HTTP \(c): \(safe)") }
            return String(localized: "HTTP \(c)")
        case .redirected(let to):
            return String(localized: "Auth required — server redirected to \(to). Check your API key or proxy (e.g. Authentik) configuration.")
        case .configurationChanged:
            return String(localized: "Server configuration changed while the request was in flight")
        case .viewerOnly:
            return String(localized: "This device is in view only mode, so it cannot change anything on the server.")
        case .unexpectedContentType(let ct, let sample):
            return String(localized: "Expected JSON, got \(ct). Body starts with: \(sample)")
        case .decode(let m, let sample):
            return String(localized: "Decode error: \(m). Body starts with: \(sample)")
        }
    }
}

// MARK: - Redirect-blocking delegate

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

// MARK: - Client

/// Marked `@MainActor` rather than `actor` so it can safely use the
/// MainActor-isolated `KeychainStore.apiKey` and the project's default
/// MainActor-isolated Decodable conformances. URLSession.data releases
/// the main actor while awaiting the network round-trip, so concurrent
/// requests still overlap on the wire.
@MainActor
final class ServerClient {
    static let shared = ServerClient()
    static let requestTimeout: TimeInterval = 30

    private let session: URLSession
    private let decoder: JSONDecoder
    private var cachedLang: String?
    private var cachedLangFingerprint: String?
    private let healthInboxContractHeader = "X-Health-Inbox-Contract"

    struct ClientConfiguration: Sendable, Equatable {
        let base: URL
        let key: String
        let fingerprint: String
    }

    /// Picks the configuration a request is sent with. A snapshot captured
    /// before an unrelated await (e.g. the server-language fetch) is honoured
    /// only if the live configuration still matches it; otherwise the request
    /// is aborted instead of going to a different server.
    static func resolveRequestConfiguration(
        captured: ClientConfiguration?,
        current: () throws -> ClientConfiguration
    ) throws -> ClientConfiguration {
        let live = try current()
        guard let captured else { return live }
        guard captured.fingerprint == live.fingerprint else { throw ServerError.configurationChanged }
        return captured
    }

    init() {
        let config = URLSessionConfiguration.default
        config.httpAdditionalHeaders = ["Accept": "application/json"]
        self.session = URLSession(configuration: config,
                                  delegate: NoRedirectDelegate(),
                                  delegateQueue: nil)
        self.decoder = JSONDecoder()
    }

    // MARK: Config

    private func config() throws -> ClientConfiguration {
        let rawURL = UserDefaults.standard.string(forKey: "serverURL") ?? ""
        guard let base = UserDefaultsSyncConfiguration.normalizedEndpoint(rawURL) else {
            throw ServerError.missingConfig
        }
        let key = KeychainStore.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else { throw ServerError.missingConfig }
        return ClientConfiguration(
            base: base,
            key: key,
            fingerprint: UserDefaultsSyncConfiguration.fingerprint(endpoint: base, apiKey: key)
        )
    }

    private func makeRequest(path: String, query: [URLQueryItem] = [],
                             configuration: ClientConfiguration,
                             inboxContract: Bool = false) throws -> URLRequest {
        let base = configuration.base
        let key = configuration.key
        guard var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw ServerError.invalidURL
        }
        comps.path = (comps.path.isEmpty ? "" : comps.path) + path
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { throw ServerError.invalidURL }
        var req = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
        req.httpMethod = "GET"
        req.setValue(key, forHTTPHeaderField: "X-API-Key")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        switch path {
        case "/api/metrics", "/api/metrics/latest", "/api/metrics/data", "/api/metrics/range", "/api/sleep/nights":
            req.setValue("2", forHTTPHeaderField: healthMetricsContractHeader)
        default:
            break
        }
        if inboxContract {
            req.setValue("2", forHTTPHeaderField: healthInboxContractHeader)
        }
        return req
    }

    private func get<T: Decodable>(_ type: T.Type, path: String, query: [URLQueryItem] = [], inboxContract: Bool = false) async throws -> T {
        let data = try await getData(path: path, query: query, inboxContract: inboxContract)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw ServerError.decode(prettyDecodeError(error), sample: sample(from: data))
        }
    }

    /// The validated JSON body of a GET: configuration-stable, non-redirected,
    /// 2xx and JSON. Decoding is left to the caller.
    private func getData(path: String, query: [URLQueryItem] = [], inboxContract: Bool = false,
                         configuration: ClientConfiguration? = nil) async throws -> Data {
        if SyncRuntime.isTestMode { throw ServerError.missingConfig }
        let requestConfiguration = try Self.resolveRequestConfiguration(captured: configuration, current: config)
        let req = try makeRequest(path: path, query: query, configuration: requestConfiguration, inboxContract: inboxContract)
        let (data, response) = try await session.data(for: req)
        guard let currentConfiguration = try? config(),
              currentConfiguration.fingerprint == requestConfiguration.fingerprint else {
            throw ServerError.configurationChanged
        }
        guard let http = response as? HTTPURLResponse else {
            throw ServerError.http(0, "no HTTP response")
        }

        let bodySample = sample(from: data)

        // Redirect (302/303/307) → auth failed. With our delegate, URLSession
        // surfaces it as a 3xx response.
        if (300..<400).contains(http.statusCode) {
            let location = http.value(forHTTPHeaderField: "Location") ?? "(unknown)"
            throw ServerError.redirected(to: location)
        }

        if !(200..<300).contains(http.statusCode) {
            throw ServerError.http(http.statusCode, bodySample)
        }

        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if !contentType.contains("json") {
            throw ServerError.unexpectedContentType(contentType.isEmpty ? "(none)" : contentType,
                                                    sample: bodySample)
        }

        return data
    }

    private func post<Body: Encodable, T: Decodable>(_ type: T.Type, path: String, body: Body, inboxContract: Bool = false,
                                                     configuration: ClientConfiguration? = nil) async throws -> T {
        try await send(type, method: "POST", path: path, body: body, inboxContract: inboxContract, configuration: configuration)
    }

    private func put<Body: Encodable, T: Decodable>(_ type: T.Type, path: String, body: Body, query: [URLQueryItem] = [], inboxContract: Bool = false, configuration: ClientConfiguration? = nil) async throws -> T {
        try await send(type, method: "PUT", path: path, body: body, query: query, inboxContract: inboxContract, configuration: configuration)
    }

    private func send<Body: Encodable, T: Decodable>(_ type: T.Type, method: String, path: String, body: Body, query: [URLQueryItem] = [], inboxContract: Bool = false, configuration: ClientConfiguration? = nil) async throws -> T {
        guard ViewerMode.allows(method: method) else { throw ServerError.viewerOnly }
        if SyncRuntime.isTestMode { throw ServerError.missingConfig }
        let requestConfiguration = try Self.resolveRequestConfiguration(captured: configuration, current: config)
        var req = try makeRequest(path: path, query: query, configuration: requestConfiguration, inboxContract: inboxContract)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: req)
        guard let currentConfiguration = try? config(),
              currentConfiguration.fingerprint == requestConfiguration.fingerprint else {
            throw ServerError.configurationChanged
        }
        guard let http = response as? HTTPURLResponse else {
            throw ServerError.http(0, "no HTTP response")
        }

        let bodySample = sample(from: data)
        if (300..<400).contains(http.statusCode) {
            let location = http.value(forHTTPHeaderField: "Location") ?? "(unknown)"
            throw ServerError.redirected(to: location)
        }
        if !(200..<300).contains(http.statusCode) {
            throw ServerError.http(http.statusCode, bodySample)
        }

        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if !contentType.contains("json") {
            throw ServerError.unexpectedContentType(contentType.isEmpty ? "(none)" : contentType,
                                                    sample: bodySample)
        }

        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw ServerError.decode(prettyDecodeError(error), sample: bodySample)
        }
    }

    private func sample(from data: Data, max: Int = 200) -> String {
        guard let s = String(data: data, encoding: .utf8) else {
            return "<\(data.count) bytes, non-UTF8>"
        }
        if s.count <= max { return s }
        return String(s.prefix(max)) + "…"
    }

    private func prettyDecodeError(_ error: Error) -> String {
        guard let dec = error as? DecodingError else {
            return error.localizedDescription
        }
        switch dec {
        case .keyNotFound(let key, let ctx):
            return "missing key '\(key.stringValue)' at \(pathString(ctx.codingPath))"
        case .typeMismatch(let type, let ctx):
            return "type mismatch (\(type)) at \(pathString(ctx.codingPath)): \(ctx.debugDescription)"
        case .valueNotFound(let type, let ctx):
            return "null for non-optional \(type) at \(pathString(ctx.codingPath))"
        case .dataCorrupted(let ctx):
            return "data corrupted at \(pathString(ctx.codingPath)): \(ctx.debugDescription)"
        @unknown default:
            return error.localizedDescription
        }
    }

    private func pathString(_ path: [CodingKey]) -> String {
        if path.isEmpty { return "<root>" }
        return path.map { $0.stringValue }.joined(separator: ".")
    }

    // MARK: Server-side language

    /// Resolve the server-side language for content endpoints (briefing,
    /// localised metric/section names). Source of truth is the user's
    /// `report_lang` on the server — fetched once and cached. UI chrome
    /// follows iOS locale separately via String Catalog.
    private func serverLang(force: Bool = false) async -> String {
        guard !SyncRuntime.isTestMode else { return "en" }
        guard let requestConfiguration = try? config() else { return "en" }
        let fingerprint = requestConfiguration.fingerprint
        if !force, let cachedLang, cachedLangFingerprint == fingerprint { return cachedLang }
        do {
            let settings = try await userSettings()
            guard let currentConfiguration = try? config(),
                  currentConfiguration.fingerprint == fingerprint else {
                return "en"
            }
            let lang = settings.reportLang ?? "en"
            cachedLang = lang
            cachedLangFingerprint = fingerprint
            return lang
        } catch {
            return "en"
        }
    }

    /// Force-refresh the cached server language. Call after the user changes
    /// it on the server (web).
    func refreshServerLang() async {
        _ = await serverLang(force: true)
    }

    /// Identifies the server, account and content language that catalog names
    /// belong to. Stays local and is never logged or displayed.
    func metricCatalogContext() async -> String {
        guard let fingerprint = try? config().fingerprint else { return "unconfigured" }
        return fingerprint + "|" + (await serverLang())
    }

    /// Account identity stays local and is never logged or displayed.
    func dashboardContext() throws -> String {
        if InsightFixtures.enabled || MetricCatalogFixtures.enabled { return "fixture" }
        guard !SyncRuntime.isTestMode else { throw ServerError.missingConfig }
        return try config().fingerprint + "|" + (cachedLang ?? "") + "|" + Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }

    func energyHistory(days: Int = 14) async throws -> EnergyHistoryResponse {
        if InsightFixtures.enabled { return try InsightFixtures.energyHistory() }
        return try await get(EnergyHistoryResponse.self, path: "/api/energy-history",
                             query: [URLQueryItem(name: "granularity", value: "day"),
                                     URLQueryItem(name: "days", value: String(days))])
    }

    // MARK: Endpoints

    func healthBriefing() async throws -> BriefingResponse {
        if InsightFixtures.enabled { return try InsightFixtures.briefing() }
        let lang = await serverLang()
        return try await get(BriefingResponse.self,
                             path: "/api/health-briefing",
                             query: [URLQueryItem(name: "lang", value: lang)])
    }

    /// Fetch the AI narrative independently of the rest of the briefing.
    /// Cold cache returns `insight: ""` + `generating: true`; the server
    /// kicks off async regen so polling this endpoint will eventually return
    /// the populated text (typically within 30-60s).
    func aiBriefing() async throws -> AIBriefingResponse {
        let lang = await serverLang()
        return try await get(AIBriefingResponse.self,
                             path: "/api/ai-briefing",
                             query: [URLQueryItem(name: "lang", value: lang)])
    }

    /// Fetches the server-owned three-domain Today snapshot. This endpoint is
    /// independent from legacy AI blocks, so factual content remains available
    /// when narrative generation is cold, disabled, or unavailable.
    func todayInsights(includeToday: Bool = false) async throws -> TodayInsightsResponse {
        if InsightFixtures.enabled {
            if ProcessInfo.processInfo.arguments.contains("--first-upload-fixture") {
                return try InsightFixtures.firstUpload(includeToday: includeToday)
            }
            return try InsightFixtures.snapshot()
        }
        let lang = await serverLang()
        var query = [URLQueryItem(name: "lang", value: lang)]
        if includeToday { query.append(URLQueryItem(name: "include_today", value: "catalog5")) }
        return try await get(TodayInsightsResponse.self, path: "/api/today-insights", query: query)
    }

    /// Whether the last upload is counted, from the same response Today polls.
    func syncCalculation() async -> SyncCalculation {
        if PostSyncFixture.enabled { return PostSyncFixture.status }
        guard let response = try? await todayInsights() else { return .unknown }
        return SyncCalculation(response.generation)
    }

    func readinessHistory(days: Int = 30) async throws -> [ReadinessPoint] {
        try await readinessHistoryResponse(days: days).points
    }

    /// Full `/api/readiness-history` response, including the server-computed
    /// `change` across the window when the server provides it.
    func readinessHistoryResponse(days: Int = 30) async throws -> ReadinessHistoryResponse {
        if InsightFixtures.enabled {
            return InsightFixtures.readinessHistoryResponse(days: days)
        }
        return try await get(ReadinessHistoryResponse.self,
                             path: "/api/readiness-history",
                             query: [URLQueryItem(name: "days", value: String(days))])
    }

    /// Per-night sleep series with the server's stage hours and efficiency
    /// verdict (`/api/sleep/nights`, health_dashboard #338).
    func sleepNights(from: String, to: String) async throws -> [SleepNight] {
        if InsightFixtures.enabled {
            return InsightFixtures.sleepNights(days: 90).filter { $0.date >= from && $0.date <= to }
        }
        return try await sleepNights(query: [URLQueryItem(name: "from", value: from),
                                             URLQueryItem(name: "to", value: to)])
    }

    /// The last `days` nights ending today in the account time zone; the
    /// server resolves the window (health_dashboard #350).
    func sleepNights(days: Int) async throws -> [SleepNight] {
        if InsightFixtures.enabled { return InsightFixtures.sleepNights(days: days) }
        guard let response = try await sleepNightsResponse(query: [URLQueryItem(name: "days", value: String(days))]) else {
            return []
        }
        if ServerWindow.honors(days: days, from: response.from, to: response.to) { return response.nights }
        // A server before #350 ignores `days` and answers its default window.
        let window = MetricDateWindow.endingToday(days: days)
        return try await sleepNights(from: window.from, to: window.to)
    }

    /// The newest night with sleep data, however old (`latest=1`, #350).
    func latestSleepNight() async throws -> SleepNight? {
        if InsightFixtures.enabled { return SleepNight.latest(in: InsightFixtures.sleepNights(days: 90)) }
        guard let response = try await sleepNightsResponse(query: [URLQueryItem(name: "latest", value: "1")]) else {
            return nil
        }
        if ServerWindow.honorsLatest(from: response.from, to: response.to, nights: response.nights.count) {
            return SleepNight.latest(in: response.nights)
        }
        // A server before #350 ignores `latest`: look back over a long window.
        let lookback = MetricDateWindow.endingToday(days: 90)
        return SleepNight.latest(in: try await sleepNights(from: lookback.from, to: lookback.to))
    }

    private func sleepNights(query: [URLQueryItem]) async throws -> [SleepNight] {
        try await sleepNightsResponse(query: query)?.nights ?? []
    }

    /// nil when the server has no such route.
    private func sleepNightsResponse(query: [URLQueryItem]) async throws -> SleepNightsResponse? {
        do {
            return try await get(SleepNightsResponse.self, path: "/api/sleep/nights", query: query)
        } catch ServerError.http(404, _) {
            // An older server without the route: no nights, not an error.
            // Other failures (auth, 5xx, decoding) stay visible.
            return nil
        }
    }

    func dashboard() async throws -> DashboardResponse {
        try await get(DashboardResponse.self, path: "/api/dashboard")
    }

    func latestMetricValues() async throws -> [LatestValue] {
        // One malformed row must not hide the others.
        (try await get([Lenient<LatestValue>]?.self, path: "/api/metrics/latest") ?? []).compactMap(\.value)
    }

    /// The newest value of one metric and its day; nil when the server has none.
    func latestMetricValue(name: String) async throws -> LatestValue? {
        try await latestMetricValues().first { $0.metric == name }
    }

    func listMetrics() async throws -> [MetricSummary] {
        if MetricCatalogFixtures.enabled { return try MetricCatalogFixtures.metrics() }
        let lang = await serverLang()
        return try await get([MetricSummary].self,
                             path: "/api/metrics",
                             query: [URLQueryItem(name: "lang", value: lang)])
    }

    func monitorSeries(key: String, from: String, to: String) async throws -> MonitorSeriesResponse {
        try await get(MonitorSeriesResponse.self, path: "/api/monitor-series",
                      query: [URLQueryItem(name: "key", value: key),
                              URLQueryItem(name: "from", value: from),
                              URLQueryItem(name: "to", value: to)])
    }

    func metricData(name: String,
                    from: String? = nil,
                    to: String? = nil,
                    days: Int? = nil,
                    bucket: String? = nil,
                    aggregation: String? = nil,
                    bySource: Bool = false) async throws -> MetricDataResponse {
        // Fixtures stand in for the server, including its `days` resolution.
        let fixtureFrom = from ?? days.map { MetricDateWindow.endingToday(days: $0).from }
        if MetricCatalogFixtures.enabled { return MetricCatalogFixtures.data(name: name, from: fixtureFrom, to: to) }
        if InsightFixtures.enabled { return InsightFixtures.metricData(name: name, from: fixtureFrom) }
        var q: [URLQueryItem] = [URLQueryItem(name: "metric", value: name)]
        if let from { q.append(URLQueryItem(name: "from", value: from)) }
        if let to { q.append(URLQueryItem(name: "to", value: to)) }
        if let days { q.append(URLQueryItem(name: "days", value: String(days))) }
        if let bucket { q.append(URLQueryItem(name: "bucket", value: bucket)) }
        if let aggregation { q.append(URLQueryItem(name: "agg", value: aggregation)) }
        if bySource {
            q.append(URLQueryItem(name: "by_source", value: "1"))
        } else if bucket == "day" {
            q.append(URLQueryItem(name: "view", value: "quantity"))
        }
        let response = try await get(MetricDataResponse.self, path: "/api/metrics/data", query: q)
        if let days, from == nil, response.window == nil {
            // A server before #350 ignores `days` and does not echo a window:
            // ask again with explicit bounds instead of its default week.
            let window = MetricDateWindow.endingToday(days: days)
            return try await metricData(name: name, from: window.from, to: to ?? window.to, bucket: bucket,
                                        aggregation: aggregation, bySource: bySource)
        }
        return response
    }

    func metricRange(name: String) async throws -> MetricDateRange {
        if MetricCatalogFixtures.enabled { return try await MetricCatalogFixtures.loadRange() }
        return try await get(MetricDateRange.self,
                      path: "/api/metrics/range",
                      query: [URLQueryItem(name: "metric", value: name)])
    }

    func userSettings() async throws -> UserSettings {
        let requested = try? config()
        let settings = try await get(UserSettings.self, path: "/api/settings")
        // `get` fails when the configuration changed meanwhile. The name lets a
        // later sign-in recognize this profile even if its key stops working.
        if let requested, (try? config()) == requested {
            try? AccountRecordStore.shared.noteProfile(settings.username, tenant: settings.tenant,
                                                       endpoint: requested.base, fingerprint: requested.fingerprint,
                                                       create: !DeviceKey.matches(requested.key))
            if DeviceKey.matches(requested.key) {
                try? AccountRecordStore.shared.noteDevice(settings.deviceID, endpoint: requested.base,
                                                          fingerprint: requested.fingerprint)
            }
        }
        return settings
    }

    // MARK: Device sign-in
    //
    // These calls manage this device's own key, so they take the server and key
    // explicitly and view only mode does not block them. Errors never carry a
    // response body: it can hold the new key.

    /// Sign-in methods of a server. A server without the route knows only keys.
    func authMethods(endpoint: URL) async throws -> [String] {
        struct Methods: Decodable { let methods: [String] }
        let (data, status) = try await accountRequest("GET", path: "/api/auth/methods", endpoint: endpoint)
        if status == 404 { return ["manual"] }
        guard status == 200 else { throw ServerError.http(status, nil) }
        return (try? decoder.decode(Methods.self, from: data))?.methods ?? ["manual"]
    }

    func exchangeDeviceCode(endpoint: URL, code: String, verifier: String) async throws -> DeviceToken {
        let body = try JSONEncoder().encode(["code": code, "verifier": verifier])
        let (data, status) = try await accountRequest("POST", path: "/api/auth/token", endpoint: endpoint, body: body)
        guard status == 200 else { throw ServerError.http(status, nil) }
        guard let token = try? decoder.decode(DeviceToken.self, from: data) else {
            throw ServerError.decode("token response", sample: "")
        }
        return token
    }

    func userSettings(endpoint: URL, apiKey: String) async throws -> UserSettings {
        let (data, status) = try await accountRequest("GET", path: "/api/settings", endpoint: endpoint, apiKey: apiKey)
        guard status == 200 else { throw ServerError.http(status, nil) }
        return try decoder.decode(UserSettings.self, from: data)
    }

    /// Revokes the calling device key. A key the server no longer knows is
    /// already revoked.
    func revokeCurrentDevice(endpoint: URL, apiKey: String) async throws {
        let (_, status) = try await accountRequest("DELETE", path: "/api/devices/current", endpoint: endpoint, apiKey: apiKey)
        guard status == 204 || status == 401 else { throw ServerError.http(status, nil) }
    }

    private func accountRequest(_ method: String, path: String, endpoint: URL, apiKey: String? = nil,
                                body: Data? = nil) async throws -> (Data, Int) {
        guard !SyncRuntime.isTestMode else { throw ServerError.missingConfig }
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { throw ServerError.invalidURL }
        components.path += path
        guard let url = components.url else { throw ServerError.invalidURL }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let apiKey { request.setValue(apiKey, forHTTPHeaderField: "X-API-Key") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ServerError.http(0, nil) }
        return (data, http.statusCode)
    }

    /// Editable profile settings: report language, time zone, sleep source.
    func reportSettings() async throws -> ReportSettingsResponse {
        try await get(ReportSettingsResponse.self, path: "/api/settings")
    }

    /// `POST /api/settings` with only the changed keys (flat string map).
    /// A changed report language refreshes the cached `?lang=` right away so
    /// server-localized texts follow it.
    func updateReportSettings(_ update: ReportSettingsUpdate, account: String) async throws {
        let body = try update.payload()
        let _: SettingsStatusResponse = try await post(SettingsStatusResponse.self, path: "/api/settings", body: body,
                                                       configuration: configuration(for: account))
        if body["report_lang"] != nil || body["timezone"] != nil {
            noteLanguageWrite(body, account: account)
            await refreshServerLang()
        }
    }

    /// After a successful settings write the cached language is the written
    /// one (or unknown), so a failed refresh cannot keep the old language.
    func noteLanguageWrite(_ body: [String: String], account: String) {
        if let lang = body["report_lang"] {
            cachedLang = lang
            cachedLangFingerprint = account
        } else {
            cachedLang = nil
            cachedLangFingerprint = nil
        }
    }

    /// The cached server language and its account (tests).
    var cachedServerLanguage: (lang: String?, account: String?) { (cachedLang, cachedLangFingerprint) }

    func sleepGoal() async throws -> SleepGoalResponse {
        try await get(SleepGoalResponse.self, path: "/api/sleep/goal")
    }

    func saveSleepGoal(_ request: SleepGoalRequest, account: String) async throws -> SleepGoalResponse {
        try await put(SleepGoalResponse.self, path: "/api/sleep/goal", body: request,
                      configuration: configuration(for: account))
    }

    /// The fingerprint of the configured account, or nil when unconfigured.
    func accountFingerprint() -> String? {
        if Self.trendsScreenFixture != nil { return "fixture-trends-account" }
        if PostSyncFixture.enabled { return "fixture-post-sync-account" }
        if MetricCatalogFixtures.enabled && PostSyncFixture.fastPolling { return "fixture-metrics-account" }
        return try? config().fingerprint
    }

    /// Test-only: JSON of the trends screen from env `TEST_TRENDS_SCREEN`. Nil outside test mode.
    private static var trendsScreenFixture: String? {
        guard SyncRuntime.isTestMode else { return nil }
        return ProcessInfo.processInfo.environment["TEST_TRENDS_SCREEN"]
    }

    /// Local cache key of the configured account: SHA-256 hex of the
    /// fingerprint. Needs no network, so a cold offline start finds its snapshot.
    func screenAccountKey() -> String? {
        accountFingerprint().map(ScreenCache.accountKey(forFingerprint:))
    }

    /// One server-driven screen, decoded leniently (unknown blocks become
    /// `.unsupported`), with the exact bytes it was decoded from.
    func screenPayload(key: String) async throws -> ScreenPayload {
        if key == "energy" || key == "sleep" { return try await screenPayload(key: key, params: [:]) }
        // Capture the account before the language await: if the account switches
        // meanwhile, the request is aborted instead of going out as the new one.
        let snapshot = try config()
        let lang = await serverLang()
        let data = try await getData(path: "/api/screens/\(key)",
                                     query: [URLQueryItem(name: "lang", value: lang)],
                                     configuration: snapshot)
        do {
            return ScreenPayload(response: try decoder.decode(ScreenResponse.self, from: data), data: data,
                                 account: ScreenCache.accountKey(forFingerprint: snapshot.fingerprint))
        } catch {
            throw ServerError.decode(prettyDecodeError(error), sample: sample(from: data))
        }
    }

    func screen(key: String) async throws -> ScreenResponse {
        try await screenPayload(key: key).response
    }

    /// Query of a screen request: lang, negotiated catalog, then the screen
    /// parameters sorted by name (`lang` and `catalog` are reserved). Values
    /// are percent-encoded when the URL is built.
    nonisolated static func screenQuery(params: [String: String], lang: String, catalog: Int = 5) -> [URLQueryItem] {
        var items = [URLQueryItem(name: "lang", value: lang), URLQueryItem(name: "catalog", value: String(catalog))]
        for name in params.keys.sorted() where name != "lang" && name != "catalog" && !name.isEmpty {
            items.append(URLQueryItem(name: name, value: params[name]))
        }
        return items
    }

    nonisolated static func screenCatalog(for key: String, params: [String: String] = [:]) -> Int {
        if key == "trends" { return 10 }
        if key == "energy" || key == "sleep" { return 9 }
        if key == "section", let section = params["section"] {
            if section == "activity" || section == "cardio" { return 9 }
            if section == "recovery" { return 8 }
        }
        return key == "metric" ? 7 : 5
    }

    func metricScreen(metric: String, days: Int) async throws -> ScreenResponse? {
        let params = ["metric": metric, "days": String(days)]
        let response: ScreenResponse
        if SyncRuntime.isTestMode {
            guard MetricCatalogFixtures.enabled else { return nil }
            if PostSyncFixture.fastPolling, metric == "active_energy" {
                response = try MetricCatalogFixtures.changingScreen(days: days)
            } else {
                guard let fixture = ProcessInfo.processInfo.environment["TEST_METRIC_SCREEN"] else { return nil }
                response = try decoder.decode(ScreenResponse.self, from: Data(fixture.utf8))
            }
        } else {
            let payload = try await screenPayload(key: "metric", params: params)
            guard payload.account == screenAccountKey() else { throw ServerError.configurationChanged }
            response = payload.response
        }
        return response.matchesMetric(metric, days: days) ? response : nil
    }

    /// One catalog v2 screen with parameters. Same account capture and lenient
    /// decoding as `screenPayload(key:)`; the payload remembers the requested
    /// parameters, which name the stored copy when the response echoes none.
    func screenPayload(key: String, params: [String: String]) async throws -> ScreenPayload {
        if key == "trends", let fixture = Self.trendsScreenFixture {
            let data = Data(fixture.utf8)
            return ScreenPayload(response: try decoder.decode(ScreenResponse.self, from: data), data: data,
                                 account: screenAccountKey() ?? "fixture", requestParams: params)
        }
        if let data = PostSyncFixture.screen(key: key, params: params) {
            return ScreenPayload(response: try decoder.decode(ScreenResponse.self, from: data), data: data,
                                 account: screenAccountKey() ?? "fixture", requestParams: params)
        }
        let snapshot = try config()
        let lang = await serverLang()
        let data = try await getData(path: "/api/screens/\(key)",
                                     query: Self.screenQuery(params: params, lang: lang, catalog: Self.screenCatalog(for: key, params: params)),
                                     configuration: snapshot)
        do {
            let response = try decoder.decode(ScreenResponse.self, from: data)
            if key == "metric", response.enabled, response.lang != lang ||
                (cachedLangFingerprint == snapshot.fingerprint && cachedLang != lang) {
                throw ServerError.configurationChanged
            }
            return ScreenPayload(response: response, data: data,
                                 account: ScreenCache.accountKey(forFingerprint: snapshot.fingerprint),
                                 requestParams: params)
        } catch let error as ServerError {
            throw error
        } catch {
            throw ServerError.decode(prettyDecodeError(error), sample: sample(from: data))
        }
    }

    func screen(key: String, params: [String: String]) async throws -> ScreenResponse {
        try await screenPayload(key: key, params: params).response
    }

    /// The current configuration, only if it is still the given account.
    private func configuration(for account: String) throws -> ClientConfiguration {
        let current = try config()
        guard current.fingerprint == account else { throw ServerError.configurationChanged }
        return current
    }

    func inbox(limit: Int = 20, cursor: String? = nil, filter: String? = nil, kind: String? = nil) async throws -> InboxFeedResponse {
        if InboxFixtures.enabled { return try InboxFixtures.feed(filter: filter) }
        let lang = await serverLang()
        var query = [
            URLQueryItem(name: "lang", value: lang),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        if let cursor, !cursor.isEmpty {
            query.append(URLQueryItem(name: "cursor", value: cursor))
        }
        if let filter, !filter.isEmpty {
            query.append(URLQueryItem(name: "filter", value: filter))
        }
        if let kind, !kind.isEmpty {
            query.append(URLQueryItem(name: "kind", value: kind))
        }
        return try await get(InboxFeedResponse.self, path: "/api/inbox", query: query, inboxContract: true)
    }

    func pendingInboxPrompts() async throws -> InboxPendingResponse {
        if InboxFixtures.enabled { return InboxFixtures.pending() }
        let lang = await serverLang()
        return try await get(
            InboxPendingResponse.self,
            path: "/api/inbox/pending",
            query: [URLQueryItem(name: "lang", value: lang)],
            inboxContract: true
        )
    }

    func inboxItem(id: String) async throws -> InboxDetailResponse {
        if InboxFixtures.enabled { return try InboxFixtures.detail(id: id) }
        let lang = await serverLang()
        return try await get(
            InboxDetailResponse.self,
            path: "/api/inbox/\(id)",
            query: [URLQueryItem(name: "lang", value: lang)],
            inboxContract: true
        )
    }

    func answerInboxPrompt(promptID: String, answer: String) async throws -> PromptAnswerResponse {
        if InboxFixtures.enabled { return InboxFixtures.answer(answer) }
        return try await post(
            PromptAnswerResponse.self,
            path: "/api/prompts/\(promptID)/answer",
            body: PromptAnswerRequest(answer: answer, channel: "ios_app"),
            inboxContract: true
        )
    }

    func markInboxItemRead(id: String) async throws -> InboxReadResponse {
        if InboxFixtures.enabled { return try InboxFixtures.read(id: id) }
        struct EmptyBody: Encodable {}
        return try await post(
            InboxReadResponse.self,
            path: "/api/inbox/\(id)/read",
            body: EmptyBody(),
            inboxContract: true
        )
    }

    func markAllInboxRead(before: String? = nil) async throws -> InboxReadAllResponse {
        if InboxFixtures.enabled { return try InboxFixtures.readAll() }
        return try await post(
            InboxReadAllResponse.self,
            path: "/api/inbox/read-all",
            body: InboxReadAllRequest(before: before),
            inboxContract: true
        )
    }

    func notificationPreferences() async throws -> NotificationPreferencesResponse {
        // `lang` makes the server localize the daytime rule titles/descriptions.
        let lang = await serverLang()
        return try await get(NotificationPreferencesResponse.self, path: "/api/notifications/preferences",
                             query: [URLQueryItem(name: "lang", value: lang)])
    }

    func notificationPreferences(endpoint: URL, apiKey: String) async throws -> NotificationPreferencesResponse {
        guard !SyncRuntime.isTestMode else { throw ServerError.missingConfig }
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        let basePath = components?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        let route = "/api/notifications/preferences"
        components?.path = basePath.isEmpty ? route : "/\(basePath)\(route)"
        guard let url = components?.url else {
            throw ServerError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ServerError.http(0, "Invalid response")
        }
        if (300...399).contains(http.statusCode),
           let location = http.value(forHTTPHeaderField: "Location") {
            throw ServerError.redirected(to: location)
        }
        guard (200...299).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw ServerError.http(http.statusCode, text)
        }
        do {
            return try JSONDecoder().decode(NotificationPreferencesResponse.self, from: data)
        } catch {
            let sample = String(data: data.prefix(200), encoding: .utf8) ?? ""
            throw ServerError.decode(error.localizedDescription, sample: sample)
        }
    }

    func updateNotificationPreferences(_ body: NotificationPreferencesRequest) async throws -> NotificationPreferencesResponse {
        // Snapshot the configuration before awaiting the language fetch so a
        // server/key change meanwhile cannot redirect this write.
        let snapshot = try config()
        let lang = await serverLang()
        return try await put(NotificationPreferencesResponse.self, path: "/api/notifications/preferences", body: body,
                             query: [URLQueryItem(name: "lang", value: lang)], configuration: snapshot)
    }

    /// Registers an APNs device binding against an explicit (endpoint, apiKey)
    /// snapshot without discarding the committed `binding_id` if the user
    /// switches profiles while the POST is in flight.
    func registerPushDevice(
        _ body: PushDeviceRegisterRequest,
        endpoint: URL,
        apiKey: String
    ) async throws -> PushDeviceRegisterResponse {
        guard ViewerMode.allows(method: "POST") else { throw ServerError.viewerOnly }
        guard !SyncRuntime.isTestMode else { throw ServerError.missingConfig }
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        let basePath = components?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        let route = "/api/push/devices"
        components?.path = basePath.isEmpty ? route : "/\(basePath)\(route)"
        guard let url = components?.url else {
            throw ServerError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(body)
        request.timeoutInterval = 15

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ServerError.http(0, "Invalid response")
        }
        if (300...399).contains(http.statusCode),
           let location = http.value(forHTTPHeaderField: "Location") {
            throw ServerError.redirected(to: location)
        }
        guard (200...299).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw ServerError.http(http.statusCode, text)
        }
        do {
            return try JSONDecoder().decode(PushDeviceRegisterResponse.self, from: data)
        } catch {
            let sample = String(data: data.prefix(200), encoding: .utf8) ?? ""
            throw ServerError.decode(error.localizedDescription, sample: sample)
        }
    }

    func deletePushDeviceBinding(
        deviceID: String,
        bindingID: String,
        endpoint: URL,
        apiKey: String
    ) async throws {
        try await deletePushRegistration(
            deviceID: deviceID, selector: URLQueryItem(name: "binding_id", value: bindingID),
            endpoint: endpoint, apiKey: apiKey
        )
    }

    func cancelPushRegistrationAttempt(
        deviceID: String,
        attemptID: UUID,
        endpoint: URL,
        apiKey: String
    ) async throws {
        try await deletePushRegistration(
            deviceID: deviceID,
            selector: URLQueryItem(name: "registration_attempt_id", value: attemptID.uuidString.lowercased()),
            endpoint: endpoint, apiKey: apiKey
        )
    }

    private func deletePushRegistration(
        deviceID: String,
        selector: URLQueryItem,
        endpoint: URL,
        apiKey: String
    ) async throws {
        guard !ViewerMode.isRequired else { throw ServerError.viewerOnly }
        guard !SyncRuntime.isTestMode else { throw ServerError.missingConfig }
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        let basePath = components?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        let route = "/api/push/devices/\(deviceID)"
        components?.path = basePath.isEmpty ? route : "/\(basePath)\(route)"
        components?.queryItems = [selector]
        guard let url = components?.url else {
            throw ServerError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        request.timeoutInterval = 15

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ServerError.http(0, "Invalid response")
        }
        if (300...399).contains(http.statusCode),
           let location = http.value(forHTTPHeaderField: "Location") {
            throw ServerError.redirected(to: location)
        }
        guard http.statusCode == 204 else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw ServerError.http(http.statusCode, body)
        }
    }

    /// Fetches the rich per-section page (recovery / sleep / activity /
    /// cardio): summary + KPI details + curated chart list + "How it works"
    /// explainer cards. Mirrors the web's section page.
    func section(_ key: String) async throws -> SectionResponse {
        if InsightFixtures.enabled {
            if key == "activity" || key == "cardio" {
                let activity = key == "activity"
                return SectionResponse(key: key, title: activity ? String(localized: "Activity") : String(localized: "Cardio"), summary: "", details: [
                    SectionDetail(label: activity ? "Steps" : "VO₂ max", value: activity ? "6,200" : "38.2", trend: "stable", note: nil),
                    SectionDetail(label: activity ? "Active calories" : "Blood oxygen", value: activity ? "360 kcal" : "98%", trend: "stable", note: nil),
                    SectionDetail(label: activity ? "Exercise" : "Respiratory rate", value: activity ? "24 min" : "16/min", trend: "stable", note: nil)
                ], charts: [SectionChart(metric: activity ? "step_count" : "vo2_max", agg: nil,
                                         label: activity ? "Daily steps" : "VO₂ max", unit: "", color: nil,
                                         type: activity ? "bar" : "line", stacked: false, virtual: false)], explains: [])
            }
            if ProcessInfo.processInfo.arguments.contains("--charts-fixture") {
                return SectionResponse(key: key, title: String(localized: "Recovery"), summary: "", details: [], charts: [
                    SectionChart(metric: nil, agg: nil, label: "Sleep stages", unit: "h", color: nil, type: "bar", stacked: true, virtual: false),
                    SectionChart(metric: "step_count", agg: nil, label: "Daily steps", unit: "", color: nil, type: "bar", stacked: false, virtual: false)
                ], explains: [])
            }
            return SectionResponse(key: key, title: String(localized: "Recovery"), summary: "", details: [
                SectionDetail(label: "HRV", value: "48 ms", trend: "stable", note: nil),
                SectionDetail(label: "Resting heart rate", value: "56 bpm", trend: "stable", note: nil)
            ], charts: [
                SectionChart(metric: nil, agg: nil, label: "Recovery history", unit: nil, color: nil, type: "line", stacked: false, virtual: true)
            ], explains: [])
        }
        let lang = await serverLang()
        return try await get(SectionResponse.self,
                             path: "/api/section/\(key)",
                             query: [URLQueryItem(name: "lang", value: lang)])
    }

    /// Lists the stable catalogue of section detail pages with
    /// server-localized title + subtitle. Used by Trends to render
    /// navigation rows dynamically instead of hardcoding the list and
    /// its labels. `health_dashboard` PR #90.
    func sections() async throws -> SectionsCatalogueResponse {
        if InsightFixtures.enabled {
            return SectionsCatalogueResponse(sections: [
                SectionCatalogueEntry(key: "recovery", title: String(localized: "Recovery"), subtitle: "Synthetic charts", icon: "leaf"),
                SectionCatalogueEntry(key: "activity", title: String(localized: "Activity"), subtitle: "Synthetic charts", icon: "figure.walk"),
                SectionCatalogueEntry(key: "cardio", title: String(localized: "Cardio"), subtitle: "Synthetic charts", icon: "heart")
            ])
        }
        let lang = await serverLang()
        return try await get(SectionsCatalogueResponse.self,
                             path: "/api/sections",
                             query: [URLQueryItem(name: "lang", value: lang)])
    }

    // MARK: Explanations

    /// Server-rendered explanation blocks for a value (`readiness`,
    /// `sleep_duration`, …). The key is an open string announced by another
    /// endpoint (`readiness_explanation_key`, `explanation_key`).
    func explanation(key: String, date: String? = nil) async throws -> ExplanationResponse {
        if ExplanationScreenFixtures.enabled { return try ExplanationScreenFixtures.explanation(key: key, date: date) }
        let lang = await serverLang()
        let query = Self.explanationQuery(lang: lang, date: date)
        let encoded = key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? key
        return try await get(ExplanationResponse.self, path: "/api/explanations/\(encoded)", query: query)
    }

    static func explanationQuery(lang: String, date: String?) -> [URLQueryItem] {
        var query = [URLQueryItem(name: "lang", value: lang)]
        if let date { query.append(URLQueryItem(name: "date", value: date)) }
        return query
    }

    /// Sleep duration comparison for a wake date; read for `explanation_key`.
    func sleepComparison(date: String) async throws -> SleepComparisonResponse {
        if ExplanationScreenFixtures.enabled { return ExplanationScreenFixtures.comparison() }
        if InsightFixtures.enabled, let night = SleepNight.latest(in: InsightFixtures.sleepNights(days: 90)) {
            return SleepComparisonResponse(wakeDate: night.date, status: "available", durationMinutes: 418,
                                           referenceMinutes: 460, deltaMinutes: -42)
        }
        return try await get(SleepComparisonResponse.self, path: "/api/sleep/comparison",
                      query: [URLQueryItem(name: "date", value: date)])
    }
}
