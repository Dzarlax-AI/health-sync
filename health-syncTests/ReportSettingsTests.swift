import Foundation
import Testing
@testable import health_sync

@MainActor
struct ReportSettingsTests {
    // MARK: Decoding

    @Test
    func decodesFullSettingsAndIgnoresUnknownFields() throws {
        let json = """
        {"preferred_sleep_source":"RingConn","sleep_sources":["Watch","RingConn"],"report_lang":"ru",
         "timezone":"Europe/Belgrade","report_morning_weekday":8,"report_daytime_enabled":false,
         "username":"a","future_field":{"x":1}}
        """
        let value = try JSONDecoder().decode(ReportSettingsResponse.self, from: Data(json.utf8))
        #expect(value.reportLang == "ru")
        #expect(value.timezone == "Europe/Belgrade")
        #expect(value.preferredSleepSource == "RingConn")
        #expect(value.sleepSources == ["Watch", "RingConn"])
    }

    @Test
    func decodesEmptyAndNullFields() throws {
        let value = try JSONDecoder().decode(ReportSettingsResponse.self,
                                             from: Data(#"{"sleep_sources":null}"#.utf8))
        #expect(value == ReportSettingsResponse())
    }

    @Test
    func decodesSleepGoalWithAndWithoutGoal() throws {
        let some = try JSONDecoder().decode(SleepGoalResponse.self, from: Data(
            #"{"goal":{"effective_date":"2026-12-01","goal_hours":7.5,"version":"manual-goal-v1"}}"#.utf8))
        #expect(some.goal?.goalHours == 7.5)
        #expect(some.goal?.effectiveDate == "2026-12-01")
        let none = try JSONDecoder().decode(SleepGoalResponse.self, from: Data(#"{"goal":null}"#.utf8))
        #expect(none.goal == nil)
    }

    // MARK: Encoding

    @Test
    func requestBodyIsAFlatStringMapWithOnlyChangedKeys() throws {
        let update = ReportSettingsUpdate(reportLang: "sr", timezone: "Europe/Belgrade", preferredSleepSource: "")
        let body = try String(decoding: update.requestBody(), as: UTF8.self)
        #expect(body == #"{"preferred_sleep_source":"","report_lang":"sr","timezone":"Europe\/Belgrade"}"#)
        let only = ReportSettingsUpdate(reportLang: "en")
        #expect(try only.payload() == ["report_lang": "en"])
    }

    @Test
    func sleepGoalRequestEncodesServerKeys() throws {
        let zone = try #require(TimeZone(identifier: "Europe/Belgrade"))
        let request = try SleepGoalRequest.make(hours: 7.5, now: Date(timeIntervalSince1970: 1_796_000_000), timeZone: zone)
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        #expect(Set(json.keys) == ["effective_date", "goal_hours"])
        #expect(json["goal_hours"] as? Double == 7.5)
        #expect((json["effective_date"] as? String)?.count == 10)
    }

    @Test
    func goalDateUsesTheProfileTimeZone() throws {
        // 2026-12-09 23:30 UTC is already the 10th in Auckland, still the 9th in Los Angeles.
        let instant = Date(timeIntervalSince1970: 1_796_858_400) // 2026-12-09 23:20 UTC
        let auckland = try #require(TimeZone(identifier: "Pacific/Auckland"))
        let la = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let a = SleepGoalRequest.dayString(instant, timeZone: auckland)
        let l = SleepGoalRequest.dayString(instant, timeZone: la)
        #expect(a != l)
        #expect(SleepGoalRequest.isValidDate(a) && SleepGoalRequest.isValidDate(l))
    }

    // MARK: Validation

    @Test
    func rejectsUnsupportedLanguageAndUnknownZone() {
        #expect(throws: ReportSettingsError.unsupportedLanguage) {
            try ReportSettingsUpdate(reportLang: "de").validated()
        }
        #expect(throws: ReportSettingsError.unknownTimeZone) {
            try ReportSettingsUpdate(timezone: "Mars/Olympus").validated()
        }
        #expect(throws: ReportSettingsError.unknownTimeZone) {
            try ReportSettingsUpdate(timezone: "").validated()
        }
        #expect(throws: ReportSettingsError.nothingToSave) {
            try ReportSettingsUpdate().validated()
        }
    }

    @Test
    func normalizesLanguageCase() throws {
        #expect(try ReportSettingsUpdate(reportLang: " RU ").payload() == ["report_lang": "ru"])
    }

    @Test
    func goalRangeMatchesServer() throws {
        let zone = TimeZone(identifier: "UTC")!
        for bad in [2.9, 4.99, 11.01, 14.5, .nan, .infinity] {
            #expect(throws: ReportSettingsError.goalOutOfRange) {
                try SleepGoalRequest.make(hours: bad, timeZone: zone)
            }
        }
        #expect(try SleepGoalRequest.make(hours: 5, timeZone: zone).goalHours == 5)
        #expect(try SleepGoalRequest.make(hours: 11, timeZone: zone).goalHours == 11)
        #expect(!SleepGoalRequest.isValidDate("2026-02-30"))
        #expect(!SleepGoalRequest.isValidDate("26-02-03"))
    }

    // MARK: Time zones

    @Test
    func timeZonesPutDeviceThenSavedFirstAndSearch() {
        let all = ["Europe/Belgrade", "Asia/Tokyo", "America/New_York", "Europe/Berlin"]
        let ordered = TimeZoneCatalog.identifiers(query: "", all: all, device: "Asia/Tokyo", current: "Europe/Berlin")
        #expect(ordered == ["Asia/Tokyo", "Europe/Berlin", "America/New_York", "Europe/Belgrade"])
        #expect(TimeZoneCatalog.identifiers(query: "new york", all: all, device: "Asia/Tokyo") == ["America/New_York"])
        #expect(TimeZoneCatalog.identifiers(query: "europe/bel", all: all, device: "x") == ["Europe/Belgrade"])
        #expect(TimeZoneCatalog.identifiers(query: "zzz", all: all, device: "x").isEmpty)
    }

    @Test
    func deviceZoneIsKnown() {
        #expect(TimeZone.knownTimeZoneIdentifiers.contains("Europe/Belgrade"))
        #expect(ReportSettingsUpdate.isKnownTimeZone("Europe/Belgrade"))
        #expect(TimeZoneCatalog.offsetLabel("Asia/Tokyo") == "UTC+09:00")
    }

    // MARK: Model

    private final class Recorder {
        var settings: [ReportSettingsUpdate] = []
        var goals: [SleepGoalRequest] = []
        var failSettings = false
        var failGoal = false
        var account: String? = "account-a"
        var settingsAccounts: [String] = []
        var goalAccounts: [String] = []
        /// Runs after the settings write (e.g. an account switch mid-save).
        var afterSettings: (() -> Void)?
        /// Runs while the goal request is in flight (e.g. a newer edit).
        var duringGoal: (() -> Void)?
    }

    private func model(_ rec: Recorder, goal: Double? = 8) -> ReportSettingsModel {
        struct Boom: Error {}
        let service = ReportSettingsService(
            loadSettings: {
                ReportSettingsResponse(reportLang: "en", timezone: "Europe/Belgrade",
                                       preferredSleepSource: "", sleepSources: ["Watch"])
            },
            saveSettings: { update, account in
                if rec.failSettings { throw Boom() }
                rec.settings.append(update)
                rec.settingsAccounts.append(account)
                rec.afterSettings?()
            },
            loadGoal: {
                SleepGoalResponse(goal: goal.map { .init(effectiveDate: "2026-12-01", goalHours: $0, version: "v") })
            },
            saveGoal: { request, account in
                if rec.failGoal { throw Boom() }
                rec.goals.append(request)
                rec.goalAccounts.append(account)
                rec.duringGoal?()
                return SleepGoalResponse(goal: .init(effectiveDate: request.effectiveDate,
                                                     goalHours: request.goalHours, version: "v"))
            },
            account: { rec.account }
        )
        return ReportSettingsModel(service: service, now: { Date(timeIntervalSince1970: 1_796_000_000) })
    }

    /// Codex W8: both writes go to the account that loaded the form.
    @Test
    func saveIsBoundToTheAccountThatLoadedTheForm() async {
        let rec = Recorder()
        let m = model(rec)
        await m.load()
        m.lang = "ru"
        m.setGoalHours(7)
        await m.save()
        #expect(rec.settingsAccounts == ["account-a"])
        #expect(rec.goalAccounts == ["account-a"])
    }

    /// A goal edit made while the save is in flight stays unsaved.
    @Test
    func goalEditDuringSaveStaysDirty() async {
        let rec = Recorder()
        let m = model(rec)
        await m.load()
        m.setGoalHours(7)
        rec.duringGoal = { m.setGoalHours(7.5) }
        await m.save()
        #expect(rec.goals.map(\.goalHours) == [7])
        #expect(m.goalHours == 7.5)
        #expect(m.goalIsDirty)
        #expect(m.hasChanges)
        // A save without an intervening edit becomes clean.
        rec.duringGoal = nil
        await m.save()
        #expect(rec.goals.map(\.goalHours) == [7, 7.5])
        #expect(!m.goalIsDirty)
    }

    /// The language cache follows a successful write even if the refresh fails.
    @Test
    func languageWriteReplacesTheCachedLanguage() {
        let client = ServerClient()
        client.noteLanguageWrite(["report_lang": "ru"], account: "account-a")
        #expect(client.cachedServerLanguage.lang == "ru")
        #expect(client.cachedServerLanguage.account == "account-a")
        client.noteLanguageWrite(["timezone": "Europe/Belgrade"], account: "account-a")
        #expect(client.cachedServerLanguage.lang == nil)
    }

    /// The address and key change together or not at all, and the old key is
    /// never readable next to a new address.
    @Test
    func connectionIsSavedAsAPairAndStaysRetryable() throws {
        struct Boom: Error {}
        let defaults = UserDefaults(suiteName: "connection-\(UUID().uuidString)")!
        defaults.set("https://a.example.test", forKey: "serverURL")
        var key = "key-a", refused: String?
        var pairs: [String] = []
        let connection = SavedConnection(defaults: defaults, readKey: { key }, writeKey: {
            if $0 == refused { throw Boom() }
            key = $0
            pairs.append("\(defaults.string(forKey: "serverURL")!) \(key)")
        })
        refused = "" // Sign out: a failed deletion keeps everything.
        #expect(throws: Boom.self) { try connection.replace(url: "https://a.example.test", key: "") }
        #expect(key == "key-a")
        refused = "key-b"
        #expect(throws: Boom.self) { try connection.replace(url: "https://b.example.test", key: "key-b") }
        #expect(key == "key-a" && connection.url == "https://a.example.test")
        refused = nil
        try connection.replace(url: "https://b.example.test", key: "key-b")
        #expect(key == "key-b" && connection.url == "https://b.example.test")
        #expect(!pairs.contains("https://b.example.test key-a"))

        // Key B for server C would mean B's key goes to C.
        #expect(throws: SavedConnection.Refusal.keyOfAnotherServer) { try connection.replace(url: "https://c.example.test", key: "key-b") }
        #expect(throws: SavedConnection.Refusal.invalidAddress) { try connection.replace(url: "https://u:p@b.example.test", key: "key-c") }
        #expect(key == "key-b" && connection.url == "https://b.example.test")
        try connection.replace(url: "https://b.example.test", key: "") // Sign out keeps the address.
        #expect(key == "" && connection.url == "https://b.example.test")
    }

    @Test
    func accountSwitchBeforeSaveSendsNothing() async {
        let rec = Recorder()
        let m = model(rec)
        await m.load()
        m.lang = "ru"
        m.setGoalHours(7)
        rec.account = "account-b"
        await m.save()
        #expect(rec.settings.isEmpty)
        #expect(rec.goals.isEmpty)
        if case .failed = m.saveState {} else { Issue.record("expected a failed save, got \(m.saveState)") }
    }

    @Test
    func accountSwitchBetweenTheTwoWritesStopsTheGoalWrite() async {
        let rec = Recorder()
        let m = model(rec)
        await m.load()
        m.lang = "ru"
        m.setGoalHours(7)
        rec.afterSettings = { rec.account = "account-b" }
        await m.save()
        #expect(rec.settingsAccounts == ["account-a"])
        #expect(rec.goals.isEmpty)
    }

    @Test
    func loadsAndHasNoChangesUntilEdited() async {
        let m = model(Recorder())
        await m.load()
        #expect(m.phase == .loaded)
        #expect(!m.hasChanges)
        #expect(m.goalHours == 8)
        m.lang = "ru"
        #expect(m.hasChanges)
    }

    @Test
    func savesOnlyChangedFieldsAndTheGoalSeparately() async {
        let rec = Recorder()
        let m = model(rec)
        await m.load()
        m.lang = "sr"
        m.setGoalHours(7.5)
        await m.save()
        #expect(m.saveState == .saved)
        #expect(rec.settings == [ReportSettingsUpdate(reportLang: "sr")])
        #expect(rec.goals.count == 1)
        #expect(rec.goals.first?.goalHours == 7.5)
        #expect(!m.hasChanges)
    }

    @Test
    func goalFailureAfterSettingsSavedKeepsSettingsSaved() async {
        let rec = Recorder()
        rec.failGoal = true
        let m = model(rec)
        await m.load()
        m.sleepSource = "Watch"
        m.setGoalHours(9)
        await m.save()
        guard case .failed = m.saveState else { Issue.record("expected failure"); return }
        #expect(rec.settings == [ReportSettingsUpdate(preferredSleepSource: "Watch")])
        #expect(m.update.isEmpty)
        #expect(m.goalIsDirty)
    }

    @Test
    func settingsFailureSkipsGoalAndKeepsDraft() async {
        let rec = Recorder()
        rec.failSettings = true
        let m = model(rec)
        await m.load()
        m.lang = "ru"
        m.setGoalHours(9)
        await m.save()
        guard case .failed = m.saveState else { Issue.record("expected failure"); return }
        #expect(rec.goals.isEmpty)
        #expect(m.lang == "ru")
        #expect(m.hasChanges)
    }

    @Test
    func invalidTimeZoneNeverReachesTheServer() async {
        let rec = Recorder()
        let m = model(rec)
        await m.load()
        m.timeZone = "Nowhere/Land"
        await m.save()
        guard case .failed = m.saveState else { Issue.record("expected failure"); return }
        #expect(rec.settings.isEmpty)
    }
}
