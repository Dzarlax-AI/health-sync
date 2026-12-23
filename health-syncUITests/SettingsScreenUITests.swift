import XCTest

/// Settings main screen (four cards) and its sub-screens.
final class SettingsScreenUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    private func launch(connected: Bool = true, extra: [String] = [], writable: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "-AppleLanguages", "(en)", "-AppleLocale", "en"]
        // A launch argument sits in the argument domain and masks the app's
        // own writes, so only read-only tests pin the notification defaults.
        if !writable { app.launchArguments += ["-notifyOnSync", "NO", "-morningPushEnabled", "NO"] }
        if connected { app.launchArguments.append("--settings-connected-fixture") }
        app.launchArguments += extra
        launchTestApplication(app)
        app.tabBars.buttons["Settings"].tap()
        return app
    }

    /// Toggles with a subtitle expose "title, subtitle" as their label.
    private func toggle(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    private func waitForState(_ control: XCUIElement, on: Bool, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(5)
        while isOn(control) != on && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertEqual(isOn(control), on, "Expected switch \(on ? "on" : "off"), value \(String(describing: control.value))",
                       file: file, line: line)
    }

    private func isOn(_ element: XCUIElement) -> Bool {
        switch element.value as? String {
        case "On", "1": true
        default: false
        }
    }

    // MARK: - View only

    @MainActor
    func testViewOnlyHidesUploadsAndAsksBeforeTurningOff() throws {
        // Not pinned by a launch argument: the test changes the setting.
        let app = launch(writable: true)
        openSettingsDestination("settings-account-link", in: app)
        let send = app.buttons["device-role-sync"], viewer = app.buttons["device-role-viewer"]
        XCTAssertTrue(viewer.appears(timeout: 5))
        if viewer.isSelected { send.tap(); app.alerts.buttons["Turn off"].tap() }
        XCTAssertTrue(send.wait(for: \.isSelected, toEqual: true, timeout: 5))
        viewer.tap()
        XCTAssertTrue(viewer.wait(for: \.isSelected, toEqual: true, timeout: 5))

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["settings-viewer-mode"].appears(timeout: 5))
        for id in ["sync-status-details", "settings-upload-history", "settings-notifications-link", "settings-data-link"] {
            XCTAssertFalse(app.buttons[id].exists, id)
        }

        app.buttons["settings-viewer-mode"].tap()
        XCTAssertTrue(send.appears(timeout: 5))
        send.tap()
        XCTAssertTrue(app.alerts["Turn off view only?"].appears(timeout: 5))
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(viewer.wait(for: \.isSelected, toEqual: true, timeout: 5))
        send.tap()
        app.alerts.buttons["Turn off"].tap()
        XCTAssertTrue(send.wait(for: \.isSelected, toEqual: true, timeout: 5))
    }

    @MainActor
    func testViewOnlyShowsReportSettingsWithoutSaving() throws {
        let app = launch(extra: ["-viewerMode", "YES", "--settings-open", "reports", "--report-settings-fixture"])
        XCTAssertTrue(app.staticTexts["report-viewer-mode"].appears(timeout: 5))
        XCTAssertTrue(app.buttons["report-timezone-link"].appears(timeout: 5))
        XCTAssertFalse(app.buttons["report-timezone-link"].isEnabled)
        XCTAssertFalse(app.buttons["report-save"].exists)
        XCTAssertFalse(app.buttons["report-schedule-link"].exists)
    }

    // MARK: - Main screen

    @MainActor
    func testConnectedMainScreenAndEverySubScreen() throws {
        let app = launch()
        XCTAssertTrue(app.buttons["sync-status-details"].appears(timeout: 5))
        XCTAssertTrue(app.buttons["settings-upload-history"].exists)
        XCTAssertFalse(app.buttons["settings-connect-server"].exists)
        for id in ["settings-notifications-link", "settings-data-link", "settings-account-link",
                   "settings-privacy-policy", "settings-support"] {
            scrollToElement(app.buttons[id], in: app)
            XCTAssertTrue(app.buttons[id].exists, id)
        }
        XCTAssertTrue(app.staticTexts["settings-version"].exists || app.otherElements["settings-version"].exists
                      || app.descendants(matching: .any)["settings-version"].exists)
        XCTContext.runActivity(named: "Upload history") { _ in
            openSettingsDestination("settings-upload-history", in: app)
            XCTAssertTrue(app.navigationBars["Upload data again"].appears(timeout: 5))
            goBack(app)
        }
        XCTContext.runActivity(named: "Data") { _ in checkDataScreen(app) }
        XCTContext.runActivity(named: "Notifications") { _ in checkNotificationsScreen(app) }
        XCTContext.runActivity(named: "Account") { _ in checkAccountScreen(app) }
        app.terminate()
    }

    @MainActor
    private func goBack(_ app: XCUIApplication) {
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["settings-account-link"].appears(timeout: 5))
    }

    @MainActor
    private func checkDataScreen(_ app: XCUIApplication) {
        openSettingsDestination("settings-data-link", in: app)
        XCTAssertTrue(app.navigationBars["What to upload"].appears(timeout: 5))
        for label in ["Vital signs", "Activity", "Sleep", "Other metrics", "Sync workouts",
                      "Heart rate timeline", "GPS route", "Background sync", "Sync on launch"] {
            let control = toggle(label, in: app)
            scrollToElement(control, in: app)
            XCTAssertTrue(control.exists, label)
        }
        let frequency = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "Sync frequency", "Every")).firstMatch
        scrollToElement(frequency, in: app)
        XCTAssertTrue(frequency.exists)
        goBack(app)
    }

    /// A path to every notification action.
    @MainActor
    private func checkNotificationsScreen(_ app: XCUIApplication) {
        openSettingsDestination("settings-notifications-link", in: app)
        XCTAssertTrue(app.navigationBars["Notifications"].appears(timeout: 5))
        XCTAssertTrue(toggle("Notify on sync", in: app).appears(timeout: 5))
        XCTAssertTrue(toggle("Morning & check-in pushes", in: app).exists)
        let preferences = app.buttons["notification-preferences-link"]
        scrollToElement(preferences, in: app)
        preferences.tap()
        XCTAssertTrue(app.navigationBars["Notification preferences"].appears(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Notifications"].appears(timeout: 5))
        goBack(app)
    }

    @MainActor
    private func checkAccountScreen(_ app: XCUIApplication) {
        openSettingsDestination("settings-account-link", in: app)
        XCTAssertTrue(app.navigationBars["Account & server"].appears(timeout: 5))
        let identity = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Logged in as")).firstMatch
        XCTAssertTrue(identity.appears(timeout: 5))
        let signOut = app.buttons["settings-sign-out"]
        scrollToElement(signOut, in: app)
        signOut.tap()
        let alert = app.alerts["Sign out?"]
        XCTAssertTrue(alert.appears(timeout: 5))
        XCTAssertTrue(alert.buttons["Sign out"].exists)
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertTrue(signOut.exists)
    }

    @MainActor
    func testUnconnectedMainScreenNotificationsAndDiagnostics() throws {
        let app = launch(connected: false)
        let connect = app.buttons["settings-connect-server"]
        XCTAssertTrue(connect.appears(timeout: 5))
        XCTAssertTrue(connect.isHittable)
        connect.tap()
        XCTAssertTrue(app.navigationBars["Account & server"].appears(timeout: 5))
        XCTAssertTrue(app.textFields["https://health.example.com"].appears(timeout: 5))
        XCTAssertTrue(app.buttons["settings-browser-sign-in"].exists)
        XCTAssertTrue(app.secureTextFields["your-secret-key"].exists)
        XCTAssertTrue(app.buttons["settings-test-connection"].exists)
        goBack(app)

        // Without a server there are no per-type preferences to open.
        openSettingsDestination("settings-notifications-link", in: app)
        XCTAssertTrue(toggle("Notify on sync", in: app).appears(timeout: 5))
        XCTAssertFalse(app.buttons["notification-preferences-link"].exists)
        goBack(app)

        // Five taps on the version open the hidden diagnostics.
        let version = app.descendants(matching: .any)["settings-version"].firstMatch
        scrollToElement(version, in: app)
        for _ in 0..<5 { version.tap() }
        XCTAssertTrue(app.navigationBars["Diagnostics"].appears(timeout: 5))
        app.terminate()
    }

    // MARK: - Notifications: a path to every action

    @MainActor
    func testReportsScreenSavesLanguageAndPicksTimeZone() throws {
        let app = launch(extra: ["--report-settings-fixture", "--settings-open", "reports"])
        XCTAssertTrue(app.navigationBars["Reports & language"].appears(timeout: 5))
        XCTAssertTrue(app.buttons["report-timezone-link"].appears(timeout: 5))
        XCTAssertTrue(app.buttons["report-timezone-link"].label.contains("Europe/Belgrade"))
        XCTAssertTrue(app.buttons["report-schedule-link"].exists)
        let save = app.buttons["report-save"]
        XCTAssertFalse(save.isEnabled)
        let language = app.buttons["report-language"]
        XCTAssertTrue(language.exists)
        language.tap()
        app.buttons["Русский"].tap()
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.staticTexts["report-save-status"].appears(timeout: 5))
        XCTAssertFalse(save.isEnabled)

        app.buttons["report-timezone-link"].tap()
        XCTAssertTrue(app.navigationBars["Time zone"].appears(timeout: 5))
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.appears(timeout: 5))
        search.tap()
        search.typeText("tokyo")
        let row = app.buttons["timezone-Asia/Tokyo"]
        XCTAssertTrue(row.appears(timeout: 5))
        row.tap()
        let link = app.buttons["report-timezone-link"]
        XCTAssertTrue(link.appears(timeout: 5))
        let changed = expectation(for: NSPredicate(format: "label CONTAINS %@", "Asia/Tokyo"), evaluatedWith: link)
        wait(for: [changed], timeout: 5)
        XCTAssertTrue(save.isEnabled)
        app.terminate()
    }

    @MainActor
    func testReportsScreenIsDisabledWithoutServer() throws {
        let app = launch(connected: false, extra: ["--settings-open", "reports"])
        XCTAssertTrue(app.navigationBars["Reports & language"].appears(timeout: 5))
        XCTAssertTrue(app.staticTexts["report-not-configured"].appears(timeout: 5))
        XCTAssertFalse(app.buttons["report-save"].isEnabled)
        app.terminate()
    }

    /// A launch argument such as `-notifyOnSync YES` lives in the argument
    /// domain and would mask the app's own writes, so the round trips below
    /// start from the default (off) and use the permission fixture.
    @MainActor
    func testNotificationSwitchesTurnOnAndOff() throws {
        let app = launch(extra: ["--notification-permission-granted-fixture"], writable: true)
        openSettingsDestination("settings-notifications-link", in: app)
        for title in ["Notify on sync", "Morning & check-in pushes"] {
            let control = toggle(title, in: app)
            XCTAssertTrue(control.appears(timeout: 5), title)
            // Earlier runs on the same simulator may have left the setting on.
            if isOn(control) { control.tap(); waitForState(control, on: false) }
            control.tap()
            waitForState(control, on: true)
            control.tap()
            waitForState(control, on: false)
        }
        app.terminate()
    }

    @MainActor
    func testPushServerStatesAreExplained() throws {
        let states: [(String, String, String)] = [
            ("not-configured", "push-status-not-configured", "Push notifications are not configured on this server."),
            ("untrusted-relay", "push-status-untrusted-relay", "Untrusted push relay configuration on this server."),
            ("app-attest-unsupported", "push-status-app-attest", "App Attest is not supported on this device."),
        ]
        for (fixture, id, text) in states {
            let app = launch(extra: ["-morningPushEnabled", "YES", "--push-server-status-fixture", fixture,
                                     "--settings-open", "notifications"])
            let note = app.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(note.appears(timeout: 5), fixture)
            XCTAssertEqual(note.label, text)
            app.terminate()
        }
    }

}
