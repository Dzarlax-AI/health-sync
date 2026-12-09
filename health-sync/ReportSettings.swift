import Foundation

// MARK: - Wire models for GET/POST /api/settings and GET/PUT /api/sleep/goal

/// `GET /api/settings`. Everything is optional: an older or partial answer,
/// or a field this app does not know yet, must never fail the screen.
struct ReportSettingsResponse: Decodable, Equatable, Sendable {
    var reportLang: String?
    var timezone: String?
    var preferredSleepSource: String?
    var sleepSources: [String]?

    enum CodingKeys: String, CodingKey {
        case timezone
        case reportLang = "report_lang"
        case preferredSleepSource = "preferred_sleep_source"
        case sleepSources = "sleep_sources"
    }
}

/// `GET/PUT /api/sleep/goal`. `goal` is null until a goal was saved.
struct SleepGoalResponse: Decodable, Equatable, Sendable {
    struct Goal: Decodable, Equatable, Sendable {
        var effectiveDate: String?
        var goalHours: Double?
        var version: String?

        enum CodingKeys: String, CodingKey {
            case version
            case effectiveDate = "effective_date"
            case goalHours = "goal_hours"
        }
    }

    var goal: Goal?
}

/// `POST /api/settings` answers `{"status":"ok"}`.
struct SettingsStatusResponse: Decodable, Equatable, Sendable {
    var status: String?
}

enum ReportSettingsError: Error, Equatable {
    case unsupportedLanguage
    case unknownTimeZone
    case goalOutOfRange
    case invalidDate
    case nothingToSave

    var message: String {
        switch self {
        case .unsupportedLanguage: String(localized: "Choose English, Russian or Serbian.")
        case .unknownTimeZone: String(localized: "Choose a time zone from the list.")
        case .goalOutOfRange: String(localized: "The sleep goal must be between 3 and 14 hours.")
        case .invalidDate: String(localized: "The sleep goal date is invalid.")
        case .nothingToSave: String(localized: "There is nothing to save.")
        }
    }
}

// MARK: - Settings update

/// The partial `POST /api/settings` body. The server decodes the body as a
/// flat string map, writes only the keys present and does not validate
/// `report_lang` or `timezone` itself, so this type does: a bad value would
/// otherwise be stored and quietly break report scheduling.
///
/// Report hours and daytime updates use the same server keys, but their
/// editor is Notification preferences; this type never sends them.
struct ReportSettingsUpdate: Equatable, Sendable {
    /// What `explain.ClampLang` accepts on the server.
    static let supportedLanguages = ["en", "ru", "sr"]

    var reportLang: String?
    var timezone: String?
    /// `""` restores automatic selection, any other value must be one of the
    /// server's `sleep_sources` (or the value already saved).
    var preferredSleepSource: String?

    var isEmpty: Bool { reportLang == nil && timezone == nil && preferredSleepSource == nil }

    static func isKnownTimeZone(_ identifier: String) -> Bool {
        TimeZone.knownTimeZoneIdentifiers.contains(identifier)
    }

    func validated() throws -> Self {
        guard !isEmpty else { throw ReportSettingsError.nothingToSave }
        var copy = self
        if let lang = reportLang?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            guard Self.supportedLanguages.contains(lang) else { throw ReportSettingsError.unsupportedLanguage }
            copy.reportLang = lang
        }
        if let zone = timezone?.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard Self.isKnownTimeZone(zone) else { throw ReportSettingsError.unknownTimeZone }
            copy.timezone = zone
        }
        if let source = preferredSleepSource {
            copy.preferredSleepSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return copy
    }

    /// The exact JSON object sent to the server: string keys, string values.
    func payload() throws -> [String: String] {
        let valid = try validated()
        var body: [String: String] = [:]
        if let lang = valid.reportLang { body["report_lang"] = lang }
        if let zone = valid.timezone { body["timezone"] = zone }
        if let source = valid.preferredSleepSource { body["preferred_sleep_source"] = source }
        return body
    }

    func requestBody() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(try payload())
    }
}

// MARK: - Sleep goal

/// `PUT /api/sleep/goal`. Goals are versioned by an effective date in the
/// profile's time zone; the server accepts 3 through 14 hours.
struct SleepGoalRequest: Encodable, Equatable, Sendable {
    static let hoursRange: ClosedRange<Double> = 3...14
    static let step = 0.5

    var effectiveDate: String
    var goalHours: Double

    enum CodingKeys: String, CodingKey {
        case effectiveDate = "effective_date"
        case goalHours = "goal_hours"
    }

    static func make(hours: Double, now: Date = .now, timeZone: TimeZone) throws -> SleepGoalRequest {
        guard hours.isFinite, hoursRange.contains(hours) else { throw ReportSettingsError.goalOutOfRange }
        let date = dayString(now, timeZone: timeZone)
        guard isValidDate(date) else { throw ReportSettingsError.invalidDate }
        return SleepGoalRequest(effectiveDate: date, goalHours: hours)
    }

    /// `YYYY-MM-DD` of `date` on the calendar of `timeZone`.
    static func dayString(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }

    static func isValidDate(_ string: String) -> Bool {
        guard string.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return false }
        let pieces = string.split(separator: "-").compactMap { Int($0) }
        guard pieces.count == 3 else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let components = DateComponents(year: pieces[0], month: pieces[1], day: pieces[2])
        guard let date = calendar.date(from: components) else { return false }
        return calendar.dateComponents([.year, .month, .day], from: date) == components
    }
}

// MARK: - Time zone list

enum TimeZoneCatalog {
    /// Suggested zones first (device zone, then the saved one), then the rest
    /// alphabetically, then filtered by `query`. Only identifiers the app can
    /// validate are offered.
    static func identifiers(query: String,
                            all: [String] = TimeZone.knownTimeZoneIdentifiers,
                            device: String = TimeZone.current.identifier,
                            current: String? = nil) -> [String] {
        let needle = normalize(query)
        let known = Set(all)
        var ordered: [String] = []
        for suggestion in [device, current ?? ""] where known.contains(suggestion) && !ordered.contains(suggestion) {
            ordered.append(suggestion)
        }
        ordered += all.sorted().filter { !ordered.contains($0) }
        guard !needle.isEmpty else { return ordered }
        return ordered.filter { normalize($0).contains(needle) }
    }

    /// "Europe/Belgrade" matches "belgrade", "europe belgrade" and "europe/bel".
    static func normalize(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "/", with: " ")
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
    }

    /// "Europe / Belgrade" for the primary line.
    static func displayName(_ identifier: String) -> String {
        identifier.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "/", with: " / ")
    }

    /// "UTC+01:00" for the secondary line.
    static func offsetLabel(_ identifier: String, at date: Date = .now) -> String {
        guard let zone = TimeZone(identifier: identifier) else { return "" }
        let seconds = zone.secondsFromGMT(for: date)
        let sign = seconds < 0 ? "-" : "+"
        let absolute = abs(seconds)
        return String(format: "UTC%@%02d:%02d", sign, absolute / 3600, (absolute % 3600) / 60)
    }
}

// MARK: - Screen model

/// Everything the screen needs from the server, as closures so UI-test
/// fixtures and unit tests can stand in for `ServerClient`.
struct ReportSettingsService {
    var loadSettings: @MainActor () async throws -> ReportSettingsResponse
    /// Writes go only to the given account (fingerprint); the client refuses
    /// them if the configured account is a different one.
    var saveSettings: @MainActor (ReportSettingsUpdate, String) async throws -> Void
    var loadGoal: @MainActor () async throws -> SleepGoalResponse
    var saveGoal: @MainActor (SleepGoalRequest, String) async throws -> SleepGoalResponse
    /// The configured account's fingerprint.
    var account: @MainActor () -> String?

    @MainActor
    static var live: ReportSettingsService {
        ReportSettingsService(
            loadSettings: { try await ServerClient.shared.reportSettings() },
            saveSettings: { try await ServerClient.shared.updateReportSettings($0, account: $1) },
            loadGoal: { try await ServerClient.shared.sleepGoal() },
            saveGoal: { try await ServerClient.shared.saveSleepGoal($0, account: $1) },
            account: { ServerClient.shared.accountFingerprint() }
        )
    }
}

@MainActor
@Observable
final class ReportSettingsModel {
    enum Phase: Equatable { case idle, loading, loaded, failed(String) }
    enum SaveState: Equatable { case idle, saving, saved, failed(String) }

    private let service: ReportSettingsService
    private let now: () -> Date

    private(set) var phase: Phase = .idle
    private(set) var saveState: SaveState = .idle
    private(set) var goalLoadFailed = false
    private(set) var sleepSources: [String] = []

    // Last values the server confirmed.
    private(set) var savedLang = "en"
    private(set) var savedTimeZone = TimeZone.current.identifier
    private(set) var savedSleepSource = ""
    private(set) var savedGoalHours: Double?

    // Values on screen.
    var lang = "en"
    var timeZone = TimeZone.current.identifier
    var sleepSource = ""
    private(set) var goalHours = 8.0
    private var goalEdited = false
    /// The account the form was loaded for; every write is bound to it.
    private var loadedAccount: String?

    init(service: ReportSettingsService, now: @escaping () -> Date = { .now }) {
        self.service = service
        self.now = now
    }

    func setGoalHours(_ hours: Double) {
        goalHours = min(max(hours, SleepGoalRequest.hoursRange.lowerBound), SleepGoalRequest.hoursRange.upperBound)
        goalEdited = true
    }

    var update: ReportSettingsUpdate {
        ReportSettingsUpdate(
            reportLang: lang != savedLang ? lang : nil,
            timezone: timeZone != savedTimeZone ? timeZone : nil,
            preferredSleepSource: sleepSource != savedSleepSource ? sleepSource : nil
        )
    }

    var goalIsDirty: Bool { goalEdited && !goalLoadFailed && goalHours != savedGoalHours }

    var hasChanges: Bool { !update.isEmpty || goalIsDirty }

    var isSaving: Bool { saveState == .saving }

    func load() async {
        phase = .loading
        saveState = .idle
        loadedAccount = service.account()
        let loadedSettings: Result<ReportSettingsResponse, Error>
        do { loadedSettings = .success(try await service.loadSettings()) } catch { loadedSettings = .failure(error) }
        let loadedGoal: Result<SleepGoalResponse, Error>
        do { loadedGoal = .success(try await service.loadGoal()) } catch { loadedGoal = .failure(error) }
        switch loadedSettings {
        case .success(let value):
            apply(value)
            phase = .loaded
        case .failure(let error):
            if DashboardError.isCancellation(error) { phase = .idle; return }
            phase = .failed(DashboardError.make(error)?.message ?? error.localizedDescription)
            return
        }
        switch loadedGoal {
        case .success(let value):
            applyGoal(value)
            goalLoadFailed = false
        case .failure:
            // The goal is its own endpoint; an older server without it must
            // not block language, time zone and sleep source.
            goalLoadFailed = true
        }
    }

    private func apply(_ value: ReportSettingsResponse) {
        let lang = value.reportLang?.lowercased() ?? "en"
        savedLang = lang
        self.lang = lang
        if let zone = value.timezone, !zone.isEmpty {
            savedTimeZone = zone
            timeZone = zone
        }
        let source = value.preferredSleepSource ?? ""
        savedSleepSource = source
        sleepSource = source
        sleepSources = value.sleepSources ?? []
    }

    private func applyGoal(_ value: SleepGoalResponse) {
        savedGoalHours = value.goal?.goalHours
        if let hours = savedGoalHours, hours.isFinite {
            goalHours = min(max(hours, SleepGoalRequest.hoursRange.lowerBound), SleepGoalRequest.hoursRange.upperBound)
        }
        goalEdited = false
    }

    /// Sends only what changed. Settings and goal are two endpoints: the goal
    /// is attempted after the settings, and a failure of either is reported
    /// without rolling back the part that did save.
    func save() async {
        guard !isSaving, hasChanges else { return }
        saveState = .saving
        let pending = update
        var settingsFailure: String?
        if !pending.isEmpty {
            guard let account = currentLoadedAccount() else { return }
            do {
                try await service.saveSettings(pending.validated(), account)
                if let value = pending.reportLang { savedLang = value }
                if let value = pending.timezone { savedTimeZone = value }
                if let value = pending.preferredSleepSource { savedSleepSource = value }
            } catch {
                settingsFailure = Self.message(error)
            }
        }
        if let settingsFailure {
            saveState = .failed(settingsFailure)
            return
        }
        if goalIsDirty {
            guard let account = currentLoadedAccount() else { return }
            do {
                let zone = TimeZone(identifier: savedTimeZone) ?? .current
                let request = try SleepGoalRequest.make(hours: goalHours, now: now(), timeZone: zone)
                let saved = try await service.saveGoal(request, account)
                savedGoalHours = saved.goal?.goalHours ?? request.goalHours
                // An edit made while the request was in flight stays unsaved.
                goalEdited = goalHours != savedGoalHours
            } catch {
                let reason = Self.message(error)
                saveState = .failed(pending.isEmpty
                    ? reason
                    : String(localized: "Settings saved, but the sleep goal was not: \(reason)"))
                return
            }
        }
        saveState = .saved
    }

    /// The loaded account if it is still the configured one; otherwise the
    /// save stops before sending anything to the other account.
    private func currentLoadedAccount() -> String? {
        guard let loadedAccount, service.account() == loadedAccount else {
            saveState = .failed(String(localized: "The account changed. Open this screen again."))
            return nil
        }
        return loadedAccount
    }

    private static func message(_ error: Error) -> String {
        if let known = error as? ReportSettingsError { return known.message }
        return DashboardError.make(error)?.message ?? error.localizedDescription
    }
}
