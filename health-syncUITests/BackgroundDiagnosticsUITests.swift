import XCTest

final class BackgroundDiagnosticsUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testDiagnosticsLight() throws { try checkDiagnostics(dark: false, largeText: false) }

    @MainActor
    func testDiagnosticsDarkLargeText() throws { try checkDiagnostics(dark: true, largeText: true) }

    /// A running history export shows its progress, the keep-open line and Cancel.
    @MainActor
    func testExportProgressIsVisible() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--open-diagnostics-fixture", "--export-progress-fixture",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        launchTestApplication(app)
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Diagnostics"].waitForExistence(timeout: 5))
        let headline = app.staticTexts["export-progress-headline"]
        XCTAssertTrue(headline.waitForExistence(timeout: 5))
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
        app.terminate()
    }

    @MainActor
    private func checkDiagnostics(dark: Bool, largeText: Bool) throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--background-diagnostics-fixture", "--open-diagnostics-fixture", "-AppleLanguages", "(en)"]
        if dark { app.launchArguments.append("--ui-test-force-dark-mode") }
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        launchTestApplication(app)
        // Background diagnostics now lives in the hidden diagnostics sheet,
        // which the fixture opens the way five taps on the version would.
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Diagnostics"].waitForExistence(timeout: 5))
        let title = app.staticTexts["background-diagnostics-title"]
        scrollToElement(title, in: app)
        XCTAssertTrue(title.isHittable)
        let headerAttachment = XCTAttachment(screenshot: app.screenshot())
        headerAttachment.name = dark ? "Background diagnostics dark large text" : "Background diagnostics light"
        headerAttachment.lifetime = .keepAlways
        add(headerAttachment)
        let pending = app.descendants(matching: .any).matching(identifier: "background-event-locked").firstMatch
        scrollToElement(pending, in: app, fullyVisible: true)
        XCTAssertTrue(pending.isHittable)
        XCTAssertLessThan(pending.frame.maxY, app.tabBars.firstMatch.frame.minY)
        XCTAssertTrue(pending.label.contains("Waiting for device unlock"))
        let eventAttachment = XCTAttachment(screenshot: app.screenshot())
        eventAttachment.name = dark ? "Background events dark large text" : "Background events light"
        eventAttachment.lifetime = .keepAlways
        add(eventAttachment)
        app.terminate()
    }
}
