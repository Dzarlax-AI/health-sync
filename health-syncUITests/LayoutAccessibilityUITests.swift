import XCTest

/// Accessibility-size layout of the Settings rows.
final class LayoutAccessibilityUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testSettingsRowsStackAtAccessibilityXXXL() throws {
        let app = launch(extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        app.tabBars.buttons["Settings"].tap()
        let title = element("settings-server-summary", app)
        XCTAssertTrue(title.appears(timeout: 5))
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
