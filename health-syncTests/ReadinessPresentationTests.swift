import Foundation
import Testing
@testable import health_sync

@MainActor
struct ReadinessPresentationTests {
    @Test func todayTitleRequiresAnExactValidCalendarDate() {
        #expect(ReadinessPresentation.title(date: "2026-11-09", today: "2026-11-09") == String(localized: "Today’s readiness"))
        for date in ["2026-11-08", "2024-02-29", "", "2026-02-30"] {
            #expect(ReadinessPresentation.title(date: date, today: "2026-11-09") == String(localized: "Latest value"))
        }
    }

    @Test func comparisonUsesServerChangeOnly() {
        func change(_ delta: Int) -> ReadinessChange {
            ReadinessChange(fromDate: "2026-11-01", toDate: "2026-11-09", fromScore: 55, toScore: 55 + delta, delta: delta)
        }
        #expect(ReadinessPresentation.comparison(change: change(0), pointCount: 2) == String(localized: "Unchanged from the start of this range"))
        for delta in [10, -10, 1, -1] {
            let direction = delta > 0 ? String(localized: "higher") : String(localized: "lower")
            #expect(ReadinessPresentation.comparison(change: change(delta), pointCount: 2) == String(localized: "\(abs(delta)) points \(direction) than the start of this range"))
        }
        // The server's delta wins even if the endpoint scores disagree.
        let skewed = ReadinessChange(fromDate: nil, toDate: nil, fromScore: 50, toScore: 50, delta: 4)
        #expect(ReadinessPresentation.comparison(change: skewed, pointCount: 2) == String(localized: "\(4) points \(String(localized: "higher")) than the start of this range"))
    }

    @Test func missingServerChangeIsNotDerived() {
        #expect(ReadinessPresentation.comparison(change: nil, pointCount: 0) == String(localized: "No trend yet"))
        #expect(ReadinessPresentation.comparison(change: nil, pointCount: 1) == String(localized: "No trend yet"))
        #expect(ReadinessPresentation.comparison(change: nil, pointCount: 30) == nil)
    }

    @Test func dateCaptionPreservesCalendarDateAndYear() throws {
        let date = try #require(MetricDateWindow.date("2024-02-29"))
        #expect(ReadinessPresentation.dateCaption("2024-02-29") == date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt)))
        #expect(ReadinessPresentation.dateCaption("bad") == String(localized: "Date unavailable"))
    }
}
