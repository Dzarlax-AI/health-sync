import Foundation
import Testing
@testable import health_sync

/// Catalog lookup in a given app language, independent of the simulator language.
@MainActor
private func catalogBundle(_ language: String) throws -> Bundle {
    let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
    return try #require(Bundle(path: path))
}

private func hasCyrillic(_ text: String) -> Bool {
    text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
}

/// Formatters may use narrow or non-breaking spaces; compare on plain spaces.
private func plain(_ text: String) -> String {
    text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
}

@MainActor
struct DisplayFormatTests {
    let en = Locale(identifier: "en_US")
    let ru = Locale(identifier: "ru_RU")
    let srLatn = DisplayFormat.formattingLocale(for: Locale(identifier: "sr_RS"))

    @Test func serbianFormattingUsesLatinScript() {
        #expect(srLatn.language.languageCode == .serbian)
        #expect(srLatn.language.script == .latin)
        #expect(srLatn.region == .serbia)
        let latin = Locale(identifier: "sr-Latn_RS")
        #expect(DisplayFormat.formattingLocale(for: latin).identifier == latin.identifier)
        #expect(DisplayFormat.formattingLocale(for: ru).identifier == ru.identifier)
        #expect(DisplayFormat.formattingLocale(for: en).identifier == en.identifier)
    }

    @Test func numbersFollowLocaleSeparatorsAndPrecision() {
        #expect(DisplayFormat.number(12_000, locale: en) == "12,000")
        #expect(DisplayFormat.number(56.44, locale: en) == "56.4")
        #expect(DisplayFormat.number(8_500.4, locale: en) == "8,500")
        #expect(DisplayFormat.number(42, locale: en) == "42")
        #expect(DisplayFormat.number(-3.25, locale: en) == "-3.2" || DisplayFormat.number(-3.25, locale: en) == "-3.3")
        #expect(DisplayFormat.number(56.44, locale: ru) == "56,4")
        #expect(plain(DisplayFormat.number(12_000, locale: ru)) == "12 000")
        #expect(DisplayFormat.number(56.44, locale: srLatn) == "56,4")
        #expect(DisplayFormat.number(12_000, locale: srLatn) == "12.000")
    }

    @Test func calendarDaysFormatPerStyleAndLocale() {
        #expect(DisplayFormat.day("2026-09-26", style: .caption, locale: en) == "Sep 26, 2026")
        #expect(DisplayFormat.day("2026-09-26", style: .header, locale: en) == "Saturday, September 26")
        #expect(DisplayFormat.day("2026-09-26", style: .short, locale: en) == "Sep 26")

        let ruHeader = DisplayFormat.day("2026-09-26", style: .header, locale: ru)
        #expect(ruHeader.contains("суббота") && ruHeader.contains("26") && ruHeader.contains("сентября"))

        for style in [DisplayFormat.DayStyle.header, .caption, .short, .numeric] {
            let text = DisplayFormat.day("2026-09-26", style: style, locale: srLatn)
            #expect(!hasCyrillic(text), "\(style): \(text)")
            #expect(text.contains("26"))
        }
        #expect(DisplayFormat.day("2026-09-26", style: .header, locale: srLatn).contains("septembar"))
        #expect(DisplayFormat.day("2026-09-26", style: .header, locale: srLatn).contains("subota"))
    }

    @Test func isoDayInputIsParsedInGMTAndInvalidInputIsKept() throws {
        #expect(DisplayFormat.day("2026-09-26T23:30:00Z", locale: en) == "Sep 26, 2026")
        #expect(DisplayFormat.day("2026-12-31", locale: en) == "Dec 31, 2026")
        #expect(DisplayFormat.day("2024-02-29", locale: en) == "Feb 29, 2024")
        for raw in ["bad", "", "2026-02-30", "26.09.2026"] {
            #expect(DisplayFormat.day(raw, locale: en) == raw)
        }
        let parsed = try #require(DisplayFormat.isoDay("2026-09-26"))
        #expect(MetricDateWindow.iso(parsed) == "2026-09-26")
    }

    @Test func dayRangesUseIntervalFormatting() throws {
        let start = try #require(DisplayFormat.isoDay("2026-09-20"))
        let end = try #require(DisplayFormat.isoDay("2026-09-26"))
        let range = plain(DisplayFormat.dayRange(from: start, to: end, locale: en))
        #expect(range.contains("Sep 20") && range.contains("26") && range.contains("2026"), "\(range)")
        #expect(DisplayFormat.dayRange(from: end, to: end, locale: en) == "Sep 26, 2026")
        #expect(!hasCyrillic(DisplayFormat.dayRange(from: start, to: end, locale: srLatn)))
        #expect(MetricDateWindow(from: "2026-09-26", to: "2026-09-26")?.caption == DisplayFormat.day("2026-09-26"))
    }

    @Test func hoursFollowTheLocaleClock() {
        #expect(plain(DisplayFormat.hour(7, locale: en)) == "7:00 AM")
        #expect(plain(DisplayFormat.hour(19, locale: en)) == "7:00 PM")
        #expect(DisplayFormat.hour(7, locale: ru) == "7:00")
        #expect(DisplayFormat.hour(0, locale: srLatn) == "0:00")
        #expect(DisplayFormat.hour(23, locale: ru) == "23:00")
    }

    @Test func relativeTimesSayAgo() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(DisplayFormat.relative(now.addingTimeInterval(-300), to: now, locale: en) == "5 minutes ago")
        #expect(DisplayFormat.relative(now.addingTimeInterval(7_200), to: now, locale: en) == "in 2 hours")
        #expect(DisplayFormat.relative(now.addingTimeInterval(-300), to: now, locale: ru) == "5 минут назад")
        let sr = DisplayFormat.relative(now.addingTimeInterval(-300), to: now, locale: srLatn)
        #expect(!hasCyrillic(sr) && sr.contains("5"), "\(sr)")
    }

    @Test func countedNounsUsePluralRules() throws {
        let enB = try catalogBundle("en"), ruB = try catalogBundle("ru"), srB = try catalogBundle("sr")
        let ruL = Locale(identifier: "ru"), srL = Locale(identifier: "sr")
        func days(_ n: Int, _ b: Bundle, _ l: Locale) -> String { String(localized: "Last \(n) days", bundle: b, locale: l) }
        #expect(days(1, enB, en) == "Last 1 day")
        #expect(days(7, enB, en) == "Last 7 days")
        #expect(days(1, ruB, ruL) == "Последний 1 день")
        #expect(days(3, ruB, ruL) == "Последние 3 дня")
        #expect(days(5, ruB, ruL) == "Последние 5 дней")
        #expect(days(21, ruB, ruL) == "Последний 21 день")
        #expect(days(1, srB, srL) == "Poslednji 1 dan")
        #expect(days(3, srB, srL) == "Poslednja 3 dana")
        #expect(days(7, srB, srL) == "Poslednjih 7 dana")

        #expect(String(localized: "\(1) requests exported", bundle: enB, locale: en) == "1 request exported")
        #expect(String(localized: "\(3) requests exported", bundle: ruB, locale: ruL) == "Экспортировано 3 запроса")
        #expect(String(localized: "\(5) requests exported", bundle: srB, locale: srL) == "Izvezeno je 5 zahteva")
        #expect(String(localized: "\(1) signals", bundle: enB, locale: en) == "1 signal")
        #expect(String(localized: "\(5) signals", bundle: ruB, locale: ruL) == "5 сигналов")
        #expect(String(localized: "\(2) workouts", bundle: ruB, locale: ruL) == "2 тренировки")
        #expect(String(localized: "\(1) workouts", bundle: ruB, locale: ruL) == "1 тренировка")
        #expect(String(localized: "\(1) samples", bundle: enB, locale: en) == "1 sample")
        #expect(String(localized: "\(5) samples", bundle: srB, locale: srL) == "5 uzoraka")
        #expect(String(localized: "\(1) devices", bundle: enB, locale: en) == "1 device")
        #expect(String(localized: "\(3) devices", bundle: ruB, locale: ruL) == "3 устройства")
        #expect(String(localized: "\(2) points higher than the start of this range", bundle: ruB, locale: ruL)
                == "На 2 пункта выше, чем в начале периода")
        #expect(String(localized: "\(1) points lower than the start of this range", bundle: enB, locale: en)
                == "1 point lower than the start of this range")
    }
}

@MainActor
struct SyncFailurePresentationTests {
    static let reasons: [SyncFailureReason] = [
        .configurationMissing, .testModeDisabled, .noAcknowledgement, .partialWorkoutUpload,
        .authenticationRejected, .httpStatus(503), .httpStatus(429), .httpStatus(404), .network,
        .deviceLocked, .healthUnavailable, .healthSyncFailed, .apiKeyUnavailable, .stateNotSaved,
        .cancelled, .retryScheduled, .oversized(1), .oversized(3), .historyNoReadableData,
    ]

    @Test func diagnosticMessagesRoundTrip() {
        for reason in Self.reasons {
            #expect(SyncFailureReason(diagnosticMessage: reason.diagnosticMessage) == reason)
        }
        // Messages written by earlier builds are still recognized.
        #expect(SyncFailureReason(diagnosticMessage: "Server returned HTTP 502") == .httpStatus(502))
        #expect(SyncFailureReason(diagnosticMessage: "Server rejected 4 oversized upload(s); retrying later") == .oversized(4))
        #expect(SyncFailureReason(diagnosticMessage: "Configure the server URL and API key") == .configurationMissing)
        for unknown in ["", "fixture", "HTTP 500", "Server returned HTTP ", "Server returned HTTP 5x0"] {
            #expect(SyncFailureReason(diagnosticMessage: unknown) == nil)
        }
    }

    @Test func storedMessagesStayEnglishForDiagnostics() {
        let failure = SyncFailure(.transport, .httpStatus(503))
        #expect(failure.code == .transport)
        #expect(failure.message == "Server returned HTTP 503")
    }

    @Test func httpStatusesMapToDistinctMessages() {
        let en = Locale(identifier: "en_US")
        let busy = SyncFailureReason.httpStatus(429).localizedMessage(bundle: .main, locale: en)
        let down = SyncFailureReason.httpStatus(503).localizedMessage(bundle: .main, locale: en)
        let rejected = SyncFailureReason.httpStatus(404).localizedMessage(bundle: .main, locale: en)
        #expect(Set([busy, down, rejected]).count == 3)
        #expect(down.contains("503"))
        #expect(rejected.contains("404"))
        #expect(!busy.contains("429"))
    }

    @Test func everyReasonIsTranslated() throws {
        let enB = try catalogBundle("en"), ruB = try catalogBundle("ru"), srB = try catalogBundle("sr")
        for reason in Self.reasons {
            let english = reason.localizedMessage(bundle: enB, locale: Locale(identifier: "en"))
            let russian = reason.localizedMessage(bundle: ruB, locale: Locale(identifier: "ru"))
            let serbian = reason.localizedMessage(bundle: srB, locale: Locale(identifier: "sr"))
            #expect(english != reason.diagnosticMessage, "\(reason)")
            #expect(hasCyrillic(russian), "\(reason): \(russian)")
            #expect(!hasCyrillic(serbian) && serbian != english, "\(reason): \(serbian)")
        }
        #expect(SyncFailureReason.oversized(1).localizedMessage(bundle: enB, locale: Locale(identifier: "en"))
                == "The server rejected 1 oversized upload. The app will try again later.")
        #expect(SyncFailureReason.oversized(5).localizedMessage(bundle: ruB, locale: Locale(identifier: "ru"))
                == "Сервер отклонил 5 слишком больших пакетов. Приложение повторит попытку позже.")
    }

    @Test func unknownMessagesFallBackByCodeOrStayVisibleInHistory() {
        #expect(SyncFailure(code: .locked, message: "fixture").localizedMessage == SyncFailureReason.deviceLocked.localizedMessage)
        #expect(SyncFailure(code: .rejectedAck, message: "Server did not confirm the upload").localizedMessage
                == SyncFailureReason.noAcknowledgement.localizedMessage)
        #expect(SyncFailurePresentation.historyMessage("HTTP 500") == "HTTP 500")
        #expect(SyncFailurePresentation.historyMessage("Network request failed") == SyncFailureReason.network.localizedMessage)
    }
}
