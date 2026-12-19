import XCTest

/// Screens that need no server thanks to the Inbox and explanation fixtures,
/// and the shared not-configured state.
final class ScreenFixturesUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testInboxFixtureOpensFeedAndDetail() throws {
        let app = launch(["--insights-fixture", "--inbox-fixture"])
        let open = app.buttons["today-open-inbox"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        XCTAssertTrue(app.navigationBars.staticTexts["Inbox"].waitForExistence(timeout: 5))
        // With unread items the feed opens on them; the rest is under All.
        app.segmentedControls.buttons["All"].tap()
        let report = app.staticTexts["Fixture morning report"].firstMatch
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Fixture sleep update"].firstMatch.exists)
        capture("Inbox feed", app)
        report.tap()
        XCTAssertTrue(app.staticTexts["Synthetic report body. Sleep was close to your usual range."]
            .waitForExistence(timeout: 5))
        capture("Inbox detail", app)
    }

    @MainActor
    func testExplanationFixtureOpensWhySheet() throws {
        let app = launch(["--insights-fixture", "--explanation-fixture"])
        app.tabBars.buttons["Sleep"].tap()
        let why = app.buttons["explanation-why-sleep_duration"]
        scrollToElement(why, in: app, scrollView: app.scrollViews["sleep-scroll"])
        why.tap()
        XCTAssertTrue(app.staticTexts["Fixture sleep duration"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Synthetic data."].exists)
        // Summary leads; the technical equation stays behind "More details".
        XCTAssertTrue(app.staticTexts["You slept a bit longer than usual. Keep your usual bedtime tonight."].exists
                      || app.descendants(matching: .any)["explanation-summary"].firstMatch.exists)
        let equationTerms = app.descendants(matching: .any).matching(identifier: "explanation-equation-term")
        XCTAssertEqual(equationTerms.count, 0)
        capture("Explanation sheet collapsed", app)
        let more = app.descendants(matching: .any)["explanation-more-details"].firstMatch
        XCTAssertTrue(more.exists)
        more.tap()
        XCTAssertTrue(equationTerms.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(equationTerms.containing(NSPredicate(format: "label CONTAINS %@", "Tonight's gap")).firstMatch.exists)
        capture("Explanation sheet expanded", app)
        let link = app.buttons["explanation-link-hrv"]
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
        XCTAssertTrue(app.descendants(matching: .any)["explanation-page-hrv"].firstMatch.waitForExistence(timeout: 5))
        capture("Explanation linked page", app)
    }

    @MainActor
    func testNotConfiguredTabsShareConnectServer() throws {
        let app = launch([])
        XCTAssertTrue(app.buttons["today-connect-server"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["dashboard-error-retry"].exists)
        app.tabBars.buttons["Sleep"].tap()
        let connect = app.buttons["dashboard-connect-server"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["dashboard-error-retry"].exists)
        capture("Sleep not configured", app)
        app.tabBars.buttons["Trends"].tap()
        XCTAssertTrue(app.buttons["dashboard-connect-server"].waitForExistence(timeout: 10))
        app.buttons["dashboard-connect-server"].tap()
        XCTAssertTrue(app.tabBars.buttons["Settings"].isSelected)
    }

    @MainActor
    private func launch(_ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--ui-test-force-light-mode", "-AppleLanguages", "(en)", "-AppleLocale", "en"] + extra
        launchTestApplication(app)
        return app
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
