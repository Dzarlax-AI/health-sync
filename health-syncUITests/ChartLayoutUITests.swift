import XCTest

final class ChartLayoutUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testRussianSleepRanges() throws { checkSleep(large: false) }

    @MainActor
    func testRussianSleepAndSectionChartsLargeText() throws { checkSleep(large: true) }

    @MainActor
    func testChartsHaveVoiceOverSummariesAndRanges() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--insights-fixture", "--charts-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        launchTestApplication(app)
        app.tabBars.buttons["Sleep"].tap()
        let sleep = app.descendants(matching: .any)["sleep-trend-chart"].firstMatch
        scrollToElement(sleep, in: app)
        XCTAssertEqual(sleep.label, "Trend")
        let sleepSummary = sleep.value as? String ?? ""
        XCTAssertTrue(sleepSummary.contains(" to "), sleepSummary)
        XCTAssertTrue(sleepSummary.contains("Deep"), sleepSummary)
        capture("Sleep chart", app)

        app.tabBars.buttons["Trends"].tap()
        let readiness = app.descendants(matching: .any)["readiness-history-chart"].firstMatch
        scrollToElement(readiness, in: app)
        XCTAssertEqual(readiness.label, "Recovery history")
        XCTAssertTrue((readiness.value as? String ?? "").contains("latest"))
        XCTAssertTrue(app.buttons["90d"].appears(timeout: 5))
        app.buttons["90d"].tap()
        capture("Readiness 90 days", app)
        // The score above also reads "Recovery" to VoiceOver (since #56):
        // open the section row by its identifier, not by its text.
        let recovery = app.buttons["trends-section-recovery"]
        reveal(recovery, in: app)
        recovery.tap()
        XCTAssertTrue(app.buttons["90d"].appears(timeout: 5))
        app.buttons["90d"].tap()
        reveal(app.staticTexts["Sleep stages"], in: app)
        capture("Section sleep chart", app)
        reveal(app.staticTexts["Daily steps"], in: app)
        capture("Section daily bars", app)
        app.terminate()
    }

    @MainActor
    private func checkSleep(large: Bool) {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--insights-fixture", "--charts-fixture", "--ui-test-force-dark-mode",
                               "-AppleLanguages", "(ru)", "-AppleLocale", "ru"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        launchTestApplication(app)
        app.tabBars.buttons["Сон"].tap()
        let structure = app.staticTexts["Структура сна"]
        reveal(structure, in: app)
        capture("Sleep structure \(large ? "large" : "normal")", app)
        let picker = app.buttons["sleep-range-90"]
        scrollToElement(picker, in: app, scrollView: app.scrollViews["sleep-scroll"])
        XCTAssertTrue(picker.isHittable)
        reveal(app.staticTexts["sleep-trend-title"], in: app)
        for days in [90, 7, 30] {
            app.buttons["sleep-range-\(days)"].tap()
            capture("Sleep \(days) days \(large ? "large" : "normal")", app)
            let title = app.staticTexts["sleep-trend-title"]
            XCTAssertGreaterThanOrEqual(title.frame.minX, 30, "Chart title needs an inset inside the rounded card")
            XCTAssertLessThanOrEqual(picker.frame.maxX, app.frame.width - 30)
            XCTAssertFalse(title.frame.intersects(picker.frame), "Range control must not overlap title")
        }
        let awake = app.descendants(matching: .any)["stage-legend-Awake"].firstMatch
        reveal(awake, in: app)
        XCTAssertGreaterThanOrEqual(awake.frame.minX, 30)
        XCTAssertLessThanOrEqual(awake.frame.maxX, app.frame.width - 30)
        capture("Sleep legend \(large ? "large" : "normal")", app)
        if large { checkSectionCharts(app) }
        app.terminate()
    }

    @MainActor
    private func checkSectionCharts(_ app: XCUIApplication) {
        let sleep = app.descendants(matching: .any)["sleep-trend-chart"].firstMatch
        XCTAssertTrue((sleep.value as? String ?? "").contains("Глубокий"), "Series names follow the UI language")
        app.tabBars.buttons["Тренды"].tap()
        let recovery = app.buttons["trends-section-recovery"]
        scrollToElement(recovery, in: app)
        recovery.tap()
        // The chart fixtures lie in late September; 90 days reaches them.
        XCTAssertTrue(app.buttons["90д"].appears(timeout: 5))
        app.buttons["90д"].tap()
        let steps = app.descendants(matching: .any)["section-chart-step_count"].firstMatch
        scrollToElement(steps, in: app)
        XCTAssertLessThanOrEqual(steps.frame.maxX, app.frame.width)
        capture("Section charts XXXL ru", app)
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        scrollToElement(element, in: app)
        XCTAssertTrue(element.isHittable)
        let offset = element.frame.minY - 140
        if offset > 40 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
                .withOffset(CGVector(dx: 0, dy: min(app.frame.height - 130, 140 + offset)))
            let end = start.withOffset(CGVector(dx: 0, dy: -min(offset, app.frame.height - 270)))
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
