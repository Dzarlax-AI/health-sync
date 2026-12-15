import XCTest

/// The Today sync pill stays one short line and opens a small detail sheet
/// that explains a pending retry in plain words.
final class SyncStatusUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testBundledEvening() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--insights-fixture", "--today-evening-bundle", "--sync-ui-fixture", "accepted",
                               "--ui-test-force-dark-mode", "-AppleLanguages", "(ru)", "-AppleLocale", "ru",
                               "-notifyOnSync", "NO"]
        launchTestApplication(app)
        let headline = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Самый активный час"))
        XCTAssertTrue(headline.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(headline.count, 1)
        XCTAssertTrue(app.staticTexts["60"].exists)
        XCTAssertFalse(app.staticTexts["Итоги дня"].exists)
        XCTAssertFalse(app.buttons["Подробнее"].exists)
        XCTAssertFalse(app.staticTexts["today-verdict-action"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "01:15")).firstMatch.exists)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.lifetime = .keepAlways
        add(image)
    }

    @MainActor
    func testRetryPillExplainsItselfInACompactSheet() throws {
        for dark in [false, true] {
            for large in [false, true] {
                let variant = "ru \(dark ? "dark" : "light") \(large ? "large text" : "standard text")"
                let app = launch(locale: "ru", dark: dark, large: large)
                let pill = app.buttons["today-sync-status"]
                XCTAssertTrue(pill.waitForExistence(timeout: 5), variant)
                let value = pill.value as? String ?? ""
                XCTAssertTrue(value.contains("Нет связи с сервером"), "\(variant): \(value)")
                XCTAssertTrue(value.contains("Повтор после"), "\(variant): \(value)")
                XCTAssertFalse(value.lowercased().contains("ожидание повтора"), variant)
                // One short line, not a banner.
                XCTAssertLessThanOrEqual(pill.frame.height, large ? 120 : 50, variant)
                capture("Sync pill \(variant)", app)

                pill.tap()
                let headline = app.staticTexts["sync-detail-headline"]
                XCTAssertTrue(headline.waitForExistence(timeout: 5), variant)
                XCTAssertEqual(headline.label, "Нет связи с сервером", variant)
                XCTAssertTrue(app.descendants(matching: .any)["sync-detail-next-attempt"].exists, variant)
                XCTAssertTrue(app.descendants(matching: .any)["sync-detail-what-to-do"].exists, variant)
                let action = app.buttons["sync-detail-action"]
                XCTAssertTrue(action.exists, variant)
                XCTAssertTrue(action.label.contains("Повторить сейчас"), "\(variant): \(action.label)")
                if !large {
                    // A medium sheet: Today stays visible above it.
                    XCTAssertLessThan(headline.frame.minY, app.frame.height, variant)
                    XCTAssertGreaterThan(headline.frame.minY, app.frame.height * 0.3, variant)
                }
                capture("Sync detail \(variant)", app)

                app.buttons["sync-detail-done"].tap()
                XCTAssertTrue(headline.waitForNonExistence(timeout: 5), variant)
                XCTAssertTrue(pill.isHittable, variant)
                app.terminate()
            }
        }
    }

    @MainActor
    func testDetailLeadsToSettingsExplanation() throws {
        let app = launch(locale: "en", dark: false, large: false)
        let pill = app.buttons["today-sync-status"]
        XCTAssertTrue(pill.waitForExistence(timeout: 5))
        XCTAssertTrue((pill.value as? String ?? "").contains("Retry after"))
        pill.tap()
        let settings = app.buttons["sync-detail-open-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.tabBars.buttons["Settings"].isSelected)
        let explanation = app.descendants(matching: .any)["settings-sync-explanation"]
        XCTAssertTrue(explanation.waitForExistence(timeout: 5))
        XCTAssertTrue(explanation.label.contains("Can't reach the server"), explanation.label)
        XCTAssertFalse(app.staticTexts["Retry pending"].exists)
        app.terminate()
    }

    @MainActor
    private func launch(locale: String, dark: Bool, large: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--insights-fixture", "--sync-ui-fixture", "retry-pending",
                               dark ? "--ui-test-force-dark-mode" : "--ui-test-force-light-mode",
                               "-AppleLanguages", "(\(locale))", "-AppleLocale", locale,
                               "-notifyOnSync", "NO"]
        if large {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        launchTestApplication(app)
        return app
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
