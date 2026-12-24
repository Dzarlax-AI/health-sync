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
}
