import XCTest

/// Open screens show the figures of a sync without a gesture, once the
/// (synthetic) server has counted it.
final class PostSyncRefreshUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testOpenScreensFollowASync() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--insights-fixture", "--post-sync-fixture", "--ui-test-force-light-mode",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        launchTestApplication(app)

        app.tabBars.buttons["Sleep"].tap()
        syncAndExpectNewFigures(after: 0, app)

        app.tabBars.buttons["Today"].tap()
        let energy = app.descendants(matching: .any)["today-ring-energy"].firstMatch
        XCTAssertTrue(energy.waitForExistence(timeout: 10))
        energy.tap()
        syncAndExpectNewFigures(after: 1, app)

        app.tabBars.buttons["Trends"].tap()
        let activity = app.buttons["trends-section-activity"]
        scrollToElement(activity, in: app, scrollView: app.scrollViews["trends-scroll"])
        activity.tap()
        XCTAssertTrue(figures(2, app).waitForExistence(timeout: 10))
        let week = app.segmentedControls.buttons["7d"]
        XCTAssertTrue(week.waitForExistence(timeout: 5))
        week.tap()
        XCTAssertTrue(figures(2, app).waitForExistence(timeout: 10))
        // The period and the scroll position survive the refresh.
        let scroll = app.scrollViews["section-scroll-activity"]
        scroll.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.7))
            .press(forDuration: 0.1, thenDragTo: scroll.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)),
                   withVelocity: .slow, thenHoldForDuration: 0.5)
        let position = week.frame.minY
        syncAndExpectNewFigures(after: 2, app)
        XCTAssertTrue(week.isSelected)
        XCTAssertEqual(week.frame.minY, position, accuracy: 1)
    }

    @MainActor
    private func figures(_ count: Int, _ app: XCUIApplication) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Counted syncs: \(count)")).firstMatch
    }

    @MainActor
    private func syncAndExpectNewFigures(after count: Int, _ app: XCUIApplication) {
        XCTAssertTrue(figures(count, app).waitForExistence(timeout: 10))
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName("com.dzarlax.health-sync.ui-test.sync" as CFString), nil, nil, true)
        XCTAssertTrue(figures(count + 1, app).waitForExistence(timeout: 30))
    }
}
