import Foundation
import Testing
@testable import health_sync

/// The Sleep hero shows the night's duration against the server's norm; every
/// number comes from `/api/sleep/comparison`, the app only formats it.
@MainActor
struct SleepHeroTests {
    private let night = SleepNight(date: "2026-12-05", asleepHours: 6.5, efficiency: 97)

    private func comparison(date: String = "2026-12-05", status: String = "available",
                            duration: Int? = 418, reference: Int? = 460, delta: Int? = -42) -> SleepComparisonResponse {
        SleepComparisonResponse(wakeDate: date, status: status, durationMinutes: duration,
                                referenceMinutes: reference, deltaMinutes: delta)
    }

    @Test func deltaWordingThresholds() {
        let usual = SleepPresentation.deltaCaption(0)
        #expect(SleepPresentation.deltaCaption(9) == usual)
        #expect(SleepPresentation.deltaCaption(-9) == usual)
        #expect(SleepPresentation.deltaCaption(10) != usual)
        #expect(SleepPresentation.deltaCaption(-10) != usual)
        #expect(SleepPresentation.deltaCaption(-42).contains("42"))
        #expect(SleepPresentation.deltaCaption(35).contains("35"))
        #expect(SleepPresentation.deltaCaption(-42) != SleepPresentation.deltaCaption(42))
    }

    @Test func fractionIsClampedToTheRing() {
        #expect(SleepPresentation.durationFraction(duration: 230, reference: 460) == 0.5)
        #expect(SleepPresentation.durationFraction(duration: 600, reference: 460) == 1)
        #expect(SleepPresentation.durationFraction(duration: -5, reference: 460) == 0)
        #expect(SleepPresentation.durationFraction(duration: 100, reference: 0) == nil)
    }

    @Test func heroUsesTheServerNormForTheShownNight() {
        let hero = SleepPresentation.hero(night: night, comparison: comparison())
        #expect(hero.value == SleepPresentation.hours(418.0 / 60))
        #expect(hero.fraction == 418.0 / 460.0)
        #expect(hero.caption == SleepPresentation.deltaCaption(-42))
        #expect(hero.accessibilityLabel.contains(hero.caption))
    }

    @Test func heroFallsBackToTheNightsOwnDuration() {
        let fallback = SleepPresentation.hero(night: night, comparison: nil)
        #expect(fallback.value == SleepPresentation.hours(6.5))
        #expect(fallback.fraction == nil)
        #expect(fallback.caption == String(localized: "Sleep time"))

        let cases: [SleepComparisonResponse] = [
            comparison(date: "2026-12-04"),
            comparison(status: "insufficient_history"),
            comparison(status: "no_night"),
            comparison(reference: nil),
            comparison(duration: nil),
            comparison(reference: 0),
            SleepComparisonResponse(),
        ]
        for cmp in cases {
            #expect(SleepPresentation.hero(night: night, comparison: cmp) == fallback)
        }
        // Never a "no data" placeholder while the night has a duration.
        #expect(fallback.value != SleepPresentation.placeholder)
    }

    @Test func comparisonDecodesLeniently() throws {
        let full = try JSONDecoder().decode(SleepComparisonResponse.self, from: Data(#"""
        {"wake_date":"2026-12-05","status":"available","duration_minutes":418,"reference_minutes":460,
         "delta_minutes":-42,"capture":"complete","finalization":"final","explanation_key":"sleep_duration"}
        """#.utf8))
        #expect(full.wakeDate == "2026-12-05")
        #expect(full.durationMinutes == 418)
        #expect(full.referenceMinutes == 460)
        #expect(full.deltaMinutes == -42)
        #expect(full.capture == "complete")
        #expect(full.finalization == "final")

        let sparse = try JSONDecoder().decode(SleepComparisonResponse.self, from: Data(#"""
        {"wake_date":"2026-12-05","status":"insufficient_history","duration_minutes":null,"reference_minutes":"x"}
        """#.utf8))
        #expect(sparse.durationMinutes == nil)
        #expect(sparse.referenceMinutes == nil)
        #expect(sparse.deltaMinutes == nil)
        #expect(try JSONDecoder().decode(SleepComparisonResponse.self, from: Data("{}".utf8)) == SleepComparisonResponse())
    }
}
