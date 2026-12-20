import UIKit
import XCTest

final class ViewerRefreshUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor private func launch(_ fixture: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--insights-fixture", fixture, "--fast-viewer-refresh",
                               "-viewerMode", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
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
        XCTAssertTrue(app.descendants(matching: .any)["screen-ring-energy"].firstMatch.appears(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["today-ring-energy"].firstMatch.exists)
    }
}
