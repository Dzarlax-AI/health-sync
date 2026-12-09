import XCTest

/// Captures the Settings main screen and every sub-screen as attachments, in
/// each language, connected and not. Used for visual review of the screen
/// structure; it asserts only that each screen was reachable.
final class SettingsScreenshotUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testCaptureEnglish() throws { try capture(locale: "en", settings: "Settings") }

    @MainActor
    func testCaptureRussian() throws { try capture(locale: "ru", settings: "Настройки") }

    /// Reports & language and its time zone list, in each language.
    @MainActor
    func testCaptureReportsScreens() throws {
        for (locale, settings) in [("en", "Settings"), ("ru", "Настройки"), ("sr-Latn", "Podešavanja")] {
            let app = XCUIApplication()
            app.launchArguments = ["--ui-test-mode", "--ui-test-force-light-mode", "-AppleLanguages", "(\(locale))",
                                   "-AppleLocale", locale, "--settings-connected-fixture", "--report-settings-fixture",
                                   "--settings-open", "reports"]
            launchTestApplication(app)
            app.tabBars.buttons.element(boundBy: 4).tap()
            XCTAssertTrue(app.buttons["report-timezone-link"].waitForExistence(timeout: 5))
            Thread.sleep(forTimeInterval: 1)
            shot("reports-\(locale)", app)
            app.buttons["report-timezone-link"].tap()
            Thread.sleep(forTimeInterval: 1)
            shot("reports-timezones-\(locale)", app)
            app.terminate()
        }
    }

    @MainActor
    private func capture(locale: String, settings: String) throws {
        for connected in [true, false] {
            let state = connected ? "connected" : "unconnected"
            let app = XCUIApplication()
            app.launchArguments = ["--ui-test-mode", "--ui-test-force-light-mode", "-AppleLanguages", "(\(locale))",
                                   "-AppleLocale", locale, "-notifyOnSync", "YES", "-morningPushEnabled", "YES"]
            if connected {
                app.launchArguments += ["--settings-connected-fixture", "--sync-ui-fixture", "accepted"]
            } else {
                app.launchArguments += ["--sync-ui-fixture", "not-configured"]
            }
            launchTestApplication(app)
            app.tabBars.buttons[settings].tap()
            XCTAssertTrue(app.buttons["settings-account-link"].waitForExistence(timeout: 5))
            shot("\(locale)-\(state)-main-top", app)

            let version = app.descendants(matching: .any)["settings-version"].firstMatch
            scrollToElement(version, in: app)
            shot("\(locale)-\(state)-main-bottom", app)

            let destinations = connected
                ? ["settings-notifications-link": "notifications", "settings-data-link": "data",
                   "settings-account-link": "account"]
                : ["settings-account-link": "account"]
            for (id, name) in destinations.sorted(by: { $0.value < $1.value }) {
                openSettingsDestination(id, in: app)
                Thread.sleep(forTimeInterval: 1)
                shot("\(locale)-\(state)-\(name)", app)
                if name == "data" {
                    let last = app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", locale == "ru" ? "Синхронизировать при запуске" : "Sync on launch")).firstMatch
                    scrollToElement(last, in: app)
                    shot("\(locale)-\(state)-\(name)-bottom", app)
                }
                app.navigationBars.buttons.firstMatch.tap()
                XCTAssertTrue(app.buttons["settings-account-link"].waitForExistence(timeout: 5))
            }
            app.terminate()
        }
    }

    @MainActor
    private func shot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "s1-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
