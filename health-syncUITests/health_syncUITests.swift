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
    func testBackgroundSyncToggleIsActionableAndLegibleInDarkMode() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--ui-test-force-dark-mode", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        launchTestApplication(app)

        app.tabBars.buttons["Settings"].tap()
        openSettingsDestination("settings-data-link", in: app)

        let toggle = app.switches["Background sync"]
        XCTAssertTrue(toggle.appears(timeout: 5))
        scrollToElement(toggle, in: app)
        if !isSwitchOn(toggle) { toggle.tap() }
        XCTAssertTrue(isSwitchOn(toggle))
        toggle.tap()
        XCTAssertFalse(isSwitchOn(toggle))

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Settings background sync toggle in dark mode"
        attachment.lifetime = .keepAlways
        add(attachment)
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
