import Foundation
import Testing
@testable import health_sync

struct WatchPagesTests {
    @Test func everyNumberHasALinkToItsPage() {
        for metric in WidgetMetric.allCases {
            #expect(WatchPage(link: WatchPage.link(to: metric)) == WatchPage(showing: metric))
        }
        #expect(WatchPage.link(to: .sleep).absoluteString == "healthsync-watch://metric/sleep")
    }

    @Test(arguments: ["healthsync://metric/sleep", "healthsync-watch://screen/sleep", "healthsync-watch://metric/pulse",
                      "healthsync-watch://metric", "healthsync-watch://metric/sleep/more"])
    func otherLinksAreIgnored(_ text: String) throws {
        #expect(WatchPage(link: try #require(URL(string: text))) == nil)
    }

    private func content(_ id: String, _ text: String, asOf: String? = nil, caption: String? = nil) -> WidgetContent {
        WidgetContent(date: "2026-12-24", generatedAt: nil,
                      values: [.init(id: id, title: id, text: text, fraction: nil, caption: caption, asOf: asOf)], conclusion: nil)
    }

    @Test func durationsAreShortOnTheWatchFace() {
        func short(_ id: String, _ text: String) -> String? { content(id, text).fittedToWatch().values[0].short }
        #expect(short("sleep", "7 ч 20 мин") == "7:20")
        #expect(short("sleep", "7 h 5 min") == "7:05")
        #expect(short("sleep", "7 ч") == "7:00")
        #expect(short("sleep", "45 мин") == "0:45")
        #expect(short("exercise", "42 min") == "42")
        #expect(short("exercise", "1 h") == "1:00")
        #expect(short("steps", "8 412") == nil)
        #expect(short("energy", "—") == nil)
    }

    @Test func earlierDaysAreInDigitsOnTheWatchFace() {
        let old = content("energy", "64", asOf: "2026-12-11", caption: "11 декабря").fittedToWatch(locale: Locale(identifier: "ru_RU"))
        #expect(old.values[0].caption == "11.12")
        #expect(content("energy", "64", asOf: "2026-12-24").fittedToWatch().values[0].caption == nil)
    }

    @Test func aMissingChosenNumberIsADash() {
        let lead = content("steps", "8 412").watchLeading(with: .energy).values
        #expect(lead.map(\.id) == ["energy", "steps"])
        #expect(lead[0].text == "—")
    }
}
