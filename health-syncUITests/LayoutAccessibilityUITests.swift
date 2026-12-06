import XCTest

/// Accessibility-size layout and VoiceOver chart summaries.
final class LayoutAccessibilityUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testSettingsRowsStackAtAccessibilityXXXL() throws {
        let app = launch(extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        app.tabBars.buttons["Settings"].tap()
        let title = element("settings-server-summary", app)
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        scrollToElement(title, in: app)
        let badge = element("settings-connection-badge", app)
        XCTAssertTrue(badge.exists)
        // The summary keeps most of the card width instead of a narrow column
        // beside the badge, and the badge moves below it.
        XCTAssertGreaterThan(title.frame.width, app.frame.width * 0.5)
        XCTAssertGreaterThanOrEqual(badge.frame.minY, title.frame.maxY - 1)
        capture("Settings server card XXXL", app)
        app.terminate()
    }

    @MainActor
    func testChartsHaveVoiceOverSummaries() throws {
        let app = launch(extra: ["--charts-fixture"])
        app.tabBars.buttons["Sleep"].tap()
        let sleep = element("sleep-trend-chart", app)
        scrollToElement(sleep, in: app)
        XCTAssertEqual(sleep.label, "Trend")
        let sleepSummary = sleep.value as? String ?? ""
        XCTAssertTrue(sleepSummary.contains(" to "), sleepSummary)
        XCTAssertTrue(sleepSummary.contains("Deep"), sleepSummary)
        capture("Sleep chart", app)

        app.tabBars.buttons["Trends"].tap()
        let readiness = element("readiness-history-chart", app)
        scrollToElement(readiness, in: app)
        XCTAssertEqual(readiness.label, "Readiness history")
        XCTAssertTrue((readiness.value as? String ?? "").contains("latest"))
        app.terminate()
    }

    @MainActor
    func testRussianSectionChartsAtAccessibilityXXXL() throws {
        let app = launch(locale: "ru", extra: ["--charts-fixture",
                                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        app.tabBars.buttons["Сон"].tap()
        let sleep = element("sleep-trend-chart", app)
        scrollToElement(sleep, in: app)
        XCTAssertTrue((sleep.value as? String ?? "").contains("Глубокий"), "Series names follow the UI language")
        capture("Sleep chart XXXL ru", app)
        app.tabBars.buttons["Тренды"].tap()
        let recovery = app.staticTexts["Восстановление"].firstMatch
        scrollToElement(recovery, in: app)
        recovery.tap()
        // The chart fixtures lie in late September; 90 days reaches them.
        XCTAssertTrue(app.buttons["90д"].waitForExistence(timeout: 5))
        app.buttons["90д"].tap()
        let steps = element("section-chart-step_count", app)
        scrollToElement(steps, in: app)
        XCTAssertLessThanOrEqual(steps.frame.maxX, app.frame.width)
        capture("Section charts XXXL ru", app)
        app.terminate()
    }

    @MainActor
    private func launch(locale: String = "en", extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--insights-fixture", "-AppleLanguages", "(\(locale))", "-AppleLocale", locale] + extra
        launchTestApplication(app)
        return app
    }

    @MainActor
    private func element(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
