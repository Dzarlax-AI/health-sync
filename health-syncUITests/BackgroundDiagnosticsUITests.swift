import XCTest

final class BackgroundDiagnosticsUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    /// A running history export shows its progress, the keep-open line and Cancel;
    /// the event journal below it stays readable.
    @MainActor
    func testExportProgressAndDiagnosticsLight() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--open-diagnostics-fixture", "--export-progress-fixture",
                               "--background-diagnostics-fixture",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        launchTestApplication(app)
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Diagnostics"].appears(timeout: 5))
        let headline = app.staticTexts["export-progress-headline"]
        XCTAssertTrue(headline.appears(timeout: 5))
        XCTAssertEqual(headline.label, "37 of ~390")
        let detail = app.staticTexts["export-progress-detail"]
        XCTAssertTrue(detail.exists)
        XCTAssertEqual(detail.label, "Metrics · March 2019")
        XCTAssertTrue(app.staticTexts["export-progress-bytes"].label.hasSuffix("written"))
        XCTAssertTrue(app.staticTexts["Keep the app open while exporting."].exists)
        XCTAssertTrue(app.buttons["export-cancel"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Export progress"
        attachment.lifetime = .keepAlways
        add(attachment)
        checkJournal(app, name: "light")
        let accepted = app.descendants(matching: .any).matching(identifier: "background-event-accepted").firstMatch
        XCTAssertTrue(accepted.label.contains("Background upload accepted ×3"))
        app.terminate()
    }

    @MainActor
    func testDiagnosticsDarkLargeText() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--background-diagnostics-fixture", "--open-diagnostics-fixture",
                               "-AppleLanguages", "(en)", "--ui-test-force-dark-mode",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchTestApplication(app)
        // Background diagnostics now lives in the hidden diagnostics sheet,
        // which the fixture opens the way five taps on the version would.
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Diagnostics"].appears(timeout: 5))
        checkJournal(app, name: "dark large text")
        app.terminate()
    }

    @MainActor
    private func checkJournal(_ app: XCUIApplication, name: String) {
        let title = app.staticTexts["background-diagnostics-title"]
        scrollToElement(title, in: app)
        XCTAssertTrue(title.isHittable)
        let headerAttachment = XCTAttachment(screenshot: app.screenshot())
        headerAttachment.name = "Background diagnostics \(name)"
        headerAttachment.lifetime = .keepAlways
        add(headerAttachment)
        let pending = app.descendants(matching: .any).matching(identifier: "background-event-locked").firstMatch
        scrollToElement(pending, in: app, fullyVisible: true)
        XCTAssertTrue(pending.isHittable)
        // The sheet covers the tab bar, so only the screen edge limits the row.
        XCTAssertLessThanOrEqual(pending.frame.maxY, app.frame.maxY)
        XCTAssertTrue(pending.label.contains("Waiting for device unlock"))
        let eventAttachment = XCTAttachment(screenshot: app.screenshot())
        eventAttachment.name = "Background events \(name)"
        eventAttachment.lifetime = .keepAlways
        add(eventAttachment)
    }
}
