//
//  health_syncUITests.swift
//  health-syncUITests
//
//  Created by Alexey Panfilov on 20. 4. 2026..
//

import XCTest

final class health_syncUITests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    @MainActor
    func testExample() throws {
        // UI tests must launch the application that they test.
        let app = XCUIApplication()
        launchTestApplication(app)

        // Use XCTAssert and related functions to verify your tests produce the correct results.
        // XCUIAutomation Documentation
        // https://developer.apple.com/documentation/xcuiautomation
    }

    @MainActor
    func testBackgroundSyncToggleIsActionable() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        launchTestApplication(app)

        app.tabBars.buttons["Settings"].tap()
        openSettingsDestination("settings-data-link", in: app)

        let toggle = app.switches["Background sync"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        scrollToElement(toggle, in: app)

        let initialValue = toggle.value as? String
        toggle.tap()
        XCTAssertNotEqual(toggle.value as? String, initialValue)

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Settings background sync toggle"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testBackgroundSyncToggleRemainsLegibleInDarkMode() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--ui-test-force-dark-mode", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        launchTestApplication(app)

        app.tabBars.buttons["Settings"].tap()
        openSettingsDestination("settings-data-link", in: app)

        let toggle = app.switches["Background sync"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        scrollToElement(toggle, in: app)
        if isSwitchOn(toggle) {
            toggle.tap()
        }
        XCTAssertFalse(isSwitchOn(toggle))

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Settings background sync toggle in dark mode"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testSettingsToggleAnnouncesLocalizedState() throws {
        let locales = [
            ("ru", "Настройки", "Фоновая синхронизация", ["Включено", "Выключено", "1", "0"]),
            ("sr", "Podešavanja", "Pozadinska sinhronizacija", ["Uključeno", "Isključeno", "1", "0"])
        ]
        for (locale, settings, label, values) in locales {
            let app = XCUIApplication()
            app.launchArguments = ["--ui-test-mode", "-AppleLanguages", "(\(locale))", "-AppleLocale", locale]
            launchTestApplication(app)
            app.tabBars.buttons[settings].tap()
            openSettingsDestination("settings-data-link", in: app)
            let toggle = app.switches[label]
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            scrollToElement(toggle, in: app)
            let initial = try XCTUnwrap(toggle.value as? String)
            XCTAssertTrue(values.contains(initial), "Unexpected switch value: \(initial)")
            toggle.tap()
            let updated = try XCTUnwrap(toggle.value as? String)
            XCTAssertTrue(values.contains(updated), "Unexpected switch value: \(updated)")
            XCTAssertNotEqual(initial, updated)
            app.terminate()
        }
    }

    /// XCUITest returns the platform switch value as either `On`/`Off` or
    /// `1`/`0` depending on the simulator runtime. Both represent the same
    /// accessible switch state.
    private func isSwitchOn(_ toggle: XCUIElement) -> Bool {
        switch toggle.value as? String {
        case "On", "1": true
        default: false
        }
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            launchTestApplication(XCUIApplication())
        }
    }
}
