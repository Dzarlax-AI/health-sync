import UIKit
import XCTest

final class IPadLayoutUITests: XCTestCase {
    @MainActor
    func testDashboardAcrossWidths() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Requires iPad")
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let original = device.orientation
        defer { device.orientation = original }
        device.orientation = .portrait

        let app = XCUIApplication()
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "trends_v10_ru", withExtension: "json"))
        app.launchEnvironment["TEST_TRENDS_SCREEN"] = try String(contentsOf: file, encoding: .utf8)
        app.launchArguments = ["--ui-test-mode", "--insights-fixture", "--post-sync-fixture",
                               "--metrics-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        launchTestApplication(app)

        let energy = app.buttons["today-ring-energy"]
        let recovery = app.buttons["today-ring-recovery"]
        XCTAssertTrue(recovery.appears(timeout: 10))
        XCTAssertTrue(recovery.isSelected)
        energy.tap()
        let week = app.segmentedControls.buttons["7d"]
        XCTAssertTrue(week.appears(timeout: 5))
        week.tap()
        recovery.tap()
        energy.tap()
        XCTAssertTrue(week.appears(timeout: 5))
        XCTAssertTrue(week.isSelected)

        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            device.orientation = orientation
            let name = orientation == .portrait ? "portrait" : "landscape"
            XCTAssertTrue(energy.appears(timeout: 5))
            XCTAssertTrue(energy.isSelected)
            XCTAssertTrue(week.isSelected)
            if orientation == .portrait {
                XCTAssertLessThan(energy.frame.midX, recovery.frame.midX)
                XCTAssertGreaterThan(week.frame.midY, energy.frame.maxY)
            } else {
                // Frames read during the rotation animation are tilted.
                let rotated = expectation(for: NSPredicate { _, _ in
                    energy.frame.midY < recovery.frame.midY && week.frame.midX > energy.frame.maxX
                }, evaluatedWith: nil)
                wait(for: [rotated], timeout: 5)
                XCTAssertGreaterThan(week.frame.midX, energy.frame.maxX)
            }
            capture("today-\(name)", app)

            open("Sleep", app)
            XCTAssertTrue(app.scrollViews["sleep-scroll"].appears(timeout: 5))
            capture("sleep-\(name)", app)

            open("Trends", app)
            let first = app.buttons["week-day-0"]
            let last = app.buttons["week-day-6"]
            let scroll = app.scrollViews["trends-scroll"]
            XCTAssertTrue(scroll.appears(timeout: 5))
            XCTAssertTrue(first.appears(timeout: 5))
            for _ in 0..<6 where orientation == .portrait && !first.isHittable {
                scroll.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.75))
                    .press(forDuration: 0.05, thenDragTo: scroll.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.36)),
                           withVelocity: 400, thenHoldForDuration: 0)
            }
            XCTAssertTrue(first.isHittable && last.isHittable)
            first.tap()
            last.tap()
            XCTAssertTrue(first.isSelected && last.isSelected)
            capture("week-\(name)", app)
            app.buttons["Clear selection"].tap()
            XCTAssertFalse(first.isSelected || last.isSelected)

            open("Metrics", app)
            let row = app.buttons["metric-row-active_energy"]
            XCTAssertTrue(row.appears(timeout: 5))
            if orientation == .portrait {
                XCTAssertTrue(app.staticTexts["metrics-hint"].exists)
                row.tap()
            }
            let detail = app.scrollViews["metric-detail-active_energy"]
            XCTAssertTrue(detail.appears(timeout: 5))
            let title = app.staticTexts["metric-title"]
            XCTAssertEqual(title.label, "Active energy")
            XCTAssertTrue(title.isHittable)
            XCTAssertTrue(row.isSelected)
            XCTAssertGreaterThan(detail.frame.minX, row.frame.midX)
            capture("metrics-\(name)", app)
            if orientation == .landscapeLeft {
                let search = app.searchFields.firstMatch
                XCTAssertTrue(search.appears(timeout: 5))
                search.tap()
                search.typeText("mixed")
                XCTAssertTrue(app.buttons["metric-row-mixed_metric"].appears(timeout: 5))
                XCTAssertTrue(detail.exists)
                search.typeText("\n")
            }

            open("Settings", app)
            XCTAssertTrue(app.buttons["settings-viewer-mode"].appears(timeout: 5))
            for id in ["sync-status-details", "settings-upload-history", "settings-notifications-link", "settings-data-link"] {
                XCTAssertFalse(app.buttons[id].exists)
            }
            capture("settings-\(name)", app)
            open("Today", app)
            XCTAssertTrue(energy.appears(timeout: 5))
            XCTAssertTrue(energy.isSelected)
        }
    }

    @MainActor
    func testServerRingsSharingADestination() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Requires iPad")
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let original = device.orientation
        defer { device.orientation = original }
        device.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--insights-fixture", "--today-evening-bundle",
                               "--post-sync-fixture", "--ui-test-force-dark-mode",
                               "-AppleLanguages", "(ru)", "-AppleLocale", "ru"]
        launchTestApplication(app)
        let energy = app.buttons["screen-ring-energy"]
        let activity = app.buttons["screen-ring-activity"]
        let sleep = app.buttons["screen-ring-sleep"]
        XCTAssertTrue(energy.appears(timeout: 10))
        XCTAssertTrue(energy.isSelected)
        activity.tap()
        XCTAssertTrue(activity.isSelected && !energy.isSelected)
        sleep.tap()
        XCTAssertTrue(sleep.isSelected)
        XCTAssertTrue(tab("Сегодня", app).isSelected)
        for name in ["Сегодня", "Сон", "Тренды", "Метрики", "Настройки"] {
            XCTAssertTrue(tab(name, app).isHittable)
        }
        capture("server-sleep-ru", app)
    }

    /// Saving a key rebuilds the tabs while Settings is in front. A tab opened
    /// before that lost the inset of the top bar and slid under it.
    @MainActor
    func testTabsKeepTheirPlaceAfterSigningIn() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "trends_v10_ru", withExtension: "json"))
        app.launchEnvironment["TEST_TRENDS_SCREEN"] = try String(contentsOf: file, encoding: .utf8)
        app.launchArguments = ["--ui-test-mode", "--insights-fixture", "--post-sync-fixture",
                               "--metrics-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        launchTestApplication(app)

        let marks: [(tab: String, element: XCUIElement)] = [
            ("Today", app.buttons["today-ring-recovery"]),
            ("Sleep", app.scrollViews["sleep-scroll"].staticTexts.firstMatch),
            ("Trends", app.scrollViews["trends-scroll"].staticTexts.firstMatch),
            ("Metrics", app.buttons["metric-row-active_energy"])
        ]
        func positions() -> [CGFloat] {
            marks.map { mark in
                open(mark.tab, app)
                XCTAssertTrue(mark.element.appears(timeout: 10), "\(mark.tab) has no content")
                return mark.element.frame.minY
            }
        }
        let before = positions()

        open("Settings", app)
        let connect = app.buttons["settings-connect-server"]
        XCTAssertTrue(connect.appears(timeout: 5))
        connect.tap()
        let key = app.secureTextFields.firstMatch
        XCTAssertTrue(key.appears(timeout: 5))
        key.tap()
        key.typeText("ui-test-key\n") // Return closes the keyboard over the tab bar.
        app.buttons["settings-test-connection"].tap()
        let signOut = app.buttons["settings-sign-out"]
        XCTAssertTrue(signOut.appears(timeout: 5), "The key was not saved")

        let after = positions()
        capture("after-sign-in", app)

        // Leave no key in the simulator for the other tests.
        open("Settings", app)
        scrollToElement(signOut, in: app)
        signOut.tap()
        app.alerts["Sign out?"].buttons["Sign out"].tap()
        XCTAssertTrue(signOut.waitForNonExistence(timeout: 5))

        continueAfterFailure = true
        for (mark, places) in zip(marks, zip(before, after)) {
            XCTAssertEqual(places.0, places.1, accuracy: 1, "\(mark.tab) moved after signing in")
        }
        for (mark, places) in zip(marks, zip(before, positions())) {
            XCTAssertEqual(places.0, places.1, accuracy: 1, "\(mark.tab) moved after signing out")
        }
    }

    /// The top bar on iPad is no `TabBar`; its buttons carry the symbol name.
    @MainActor private func tab(_ name: String, _ app: XCUIApplication) -> XCUIElement {
        let symbols = ["sun.max", "moon.zzz", "chart.xyaxis.line", "list.bullet", "gearshape"]
        return app.buttons.matching(NSPredicate(format: "label == %@ AND identifier IN %@", name, symbols)).firstMatch
    }

    @MainActor private func open(_ name: String, _ app: XCUIApplication) {
        let tab = tab(name, app)
        XCTAssertTrue(tab.appears(timeout: 5) && tab.isHittable)
        tab.tap()
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}
