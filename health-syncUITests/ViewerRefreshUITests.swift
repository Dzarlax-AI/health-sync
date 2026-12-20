import UIKit
import XCTest

final class ViewerRefreshUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor private func launch(_ fixtures: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--insights-fixture", "--fast-viewer-refresh",
                               "-viewerMode", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en"] + fixtures
        launchTestApplication(app)
        return app
    }

    @MainActor private func open(_ name: String, symbol: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[name]
        let button = UIDevice.current.userInterfaceIdiom == .pad ? app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier == %@", name, symbol)).firstMatch : tab
        XCTAssertTrue(button.appears(timeout: 5) && button.isHittable)
        button.tap()
    }

    private struct Reads: Decodable {
        let sleep, trends, energy, section, metrics, metric, background, early: Int
    }

    @MainActor private func reads(_ app: XCUIApplication, line: UInt = #line,
                                  until ready: @escaping (Reads) -> Bool = { _ in true }) throws -> Reads {
        let probe = app.staticTexts["viewer-reads"]
        XCTAssertTrue(probe.appears(timeout: 5), line: line)
        let current = try JSONDecoder().decode(Reads.self, from: Data(probe.label.utf8))
        if ready(current) { return current }
        let reached = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let counts = try? JSONDecoder().decode(Reads.self, from: Data(probe.label.utf8)) else { return false }
            return ready(counts)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [reached], timeout: 10), .completed, probe.label, line: line)
        return try JSONDecoder().decode(Reads.self, from: Data(probe.label.utf8))
    }

    @MainActor func testOnlyVisibleScreensPoll() throws {
        let app = launch("--post-sync-fixture", "--metrics-fixture")
        let energy = app.descendants(matching: .any)["today-ring-energy"].firstMatch
        XCTAssertTrue(energy.appears(timeout: 10))
        energy.tap()
        _ = try reads(app) { $0.energy > 0 }

        open("Sleep", symbol: "moon.zzz", in: app)
        let sleeping = try reads(app) { $0.sleep > 0 }

        open("Metrics", symbol: "list.bullet", in: app)
        let row = app.buttons["metric-row-active_energy"]
        XCTAssertTrue(row.appears(timeout: 5))
        let list = try reads(app) { $0.metrics >= sleeping.metrics + 2 }
        XCTAssertLessThanOrEqual(list.sleep, sleeping.sleep + 1)
        XCTAssertEqual(list.energy, sleeping.energy)
        let split = UIDevice.current.userInterfaceIdiom == .pad
        XCTAssertEqual(app.staticTexts["metrics-hint"].exists, split)
        row.tap()
        XCTAssertTrue(app.staticTexts["metric-series-value"].appears(timeout: 5))
        let opened = try reads(app)
        let detail = try reads(app) {
            $0.metric >= opened.metric + 2 && (!split || $0.metrics >= opened.metrics + 2)
        }
        XCTAssertEqual(detail.early, 0, "Two reads in one polling interval")
        if !split { XCTAssertEqual(detail.metrics, opened.metrics) }

        // A push covers Trends even on iPad, where Metrics keeps both columns.
        open("Trends", symbol: "chart.xyaxis.line", in: app)
        let activity = app.buttons["trends-section-activity"]
        scrollToElement(activity, in: app, scrollView: app.scrollViews["trends-scroll"])
        let trends = try reads(app) { $0.trends > detail.trends }
        XCTAssertEqual(trends.section, sleeping.section)
        activity.tap()
        XCTAssertTrue(app.scrollViews["section-scroll-activity"].appears(timeout: 5))
        let covered = try reads(app)
        let section = try reads(app) { $0.section >= covered.section + 2 }
        XCTAssertEqual(section.trends, covered.trends)
        XCTAssertEqual(section.metrics, trends.metrics)
        XCTAssertEqual(section.metric, trends.metric)
        XCTAssertEqual(section.sleep, list.sleep)

        open("Sleep", symbol: "moon.zzz", in: app)
        let resumed = try reads(app) { $0.sleep > section.sleep }
        let ticks = XCTDarwinNotificationExpectation(notificationName: "com.dzarlax.health-sync.ui-test.background-tick")
        ticks.expectedFulfillmentCount = 2
        XCUIDevice.shared.press(.home)
        XCTAssertEqual(XCTWaiter.wait(for: [ticks], timeout: 10), .completed)
        XCTAssertEqual(app.state, .runningBackground)
        app.activate()
        let activated = try reads(app)
        XCTAssertGreaterThanOrEqual(activated.sleep, resumed.sleep)
        let foreground = try reads(app) { $0.sleep > activated.sleep }
        XCTAssertEqual(foreground.background, 0)
        XCTAssertEqual(foreground.section, resumed.section)
    }

    @MainActor func testSleepRefreshesWithoutASync() {
        let app = launch("--post-sync-fixture")
        open("Sleep", symbol: "moon.zzz", in: app)
        let sleep = app.scrollViews["sleep-scroll"]
        XCTAssertTrue(sleep.appears(timeout: 5))
        let figure = sleep.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Reading '")).firstMatch
        XCTAssertTrue(figure.appears(timeout: 10))
        // The first change could be a cached snapshot yielding to the initial load.
        for _ in 0..<2 {
            let changed = sleep.staticTexts.matching(NSPredicate(
                format: "label BEGINSWITH 'Reading ' AND label != %@", figure.label)).firstMatch
            XCTAssertTrue(changed.appears(timeout: 8))
        }
    }

    @MainActor func testMetricsKeepSearchSelectionAndPeriod() {
        let app = launch("--metrics-fixture")
        open("Metrics", symbol: "list.bullet", in: app)
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.appears(timeout: 5))
        search.tap()
        search.typeText("active\n")
        let row = app.buttons["metric-row-active_energy"]
        XCTAssertTrue(row.appears(timeout: 5))
        let changedRow = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label != %@", row.identifier, row.label)).firstMatch
        XCTAssertTrue(changedRow.appears(timeout: 8))
        XCTAssertEqual(search.value as? String, "active")
        let split = app.staticTexts["metrics-hint"].exists
        row.tap()
        let week = app.segmentedControls.buttons["7d"]
        XCTAssertTrue(week.appears(timeout: 5))
        week.tap()
        XCTAssertTrue(app.staticTexts["2/7"].appears(timeout: 5))
        let value = app.staticTexts["metric-series-value"]
        XCTAssertTrue(value.appears(timeout: 5))
        let title = app.staticTexts["metric-title"]
        let initialTitle: String?
        if split, UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertTrue(title.appears(timeout: 5))
            initialTitle = title.label
        } else {
            initialTitle = nil
        }
        let changedValue = app.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND label != %@", value.identifier, value.label)).firstMatch
        XCTAssertTrue(changedValue.appears(timeout: 8))
        XCTAssertTrue(week.isSelected)
        XCTAssertTrue(app.staticTexts["2/7"].exists)
        if let initialTitle {
            let changedTitle = app.staticTexts.matching(NSPredicate(
                format: "identifier == 'metric-title' AND label != %@", initialTitle)).firstMatch
            XCTAssertTrue(changedTitle.appears(timeout: 8))
        }
        if split {
            XCTAssertTrue(row.isSelected && week.isSelected)
        } else {
            app.navigationBars.buttons.firstMatch.tap()
        }
        XCTAssertTrue(search.appears(timeout: 5))
        XCTAssertEqual(search.value as? String, "active")
    }

    @MainActor func testFirstUploadShowsServerStatus() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--first-upload-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        launchTestApplication(app)
        let status = app.staticTexts["Updating your day"]
        XCTAssertTrue(status.appears(timeout: 10) && status.isHittable)
        XCTAssertTrue(app.staticTexts["Calculating the first upload."].exists)
        // On iPhone the row's identifier covers those of its rings.
        XCTAssertTrue(app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'screen-ring-'")).firstMatch.appears(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["today-ring-energy"].firstMatch.exists)
    }
}
