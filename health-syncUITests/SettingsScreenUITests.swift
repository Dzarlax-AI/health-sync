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
        XCTAssertTrue(viewer.waitForExistence(timeout: 5))
        if viewer.isSelected { send.tap(); app.alerts.buttons["Turn off"].tap() }
        XCTAssertTrue(send.wait(for: \.isSelected, toEqual: true, timeout: 5))
        viewer.tap()
        XCTAssertTrue(viewer.wait(for: \.isSelected, toEqual: true, timeout: 5))

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["settings-viewer-mode"].waitForExistence(timeout: 5))
        for id in ["sync-status-details", "settings-upload-history", "settings-notifications-link", "settings-data-link"] {
            XCTAssertFalse(app.buttons[id].exists, id)
        }

        app.buttons["settings-viewer-mode"].tap()
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()
        XCTAssertTrue(app.alerts["Turn off view only?"].waitForExistence(timeout: 5))
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(viewer.wait(for: \.isSelected, toEqual: true, timeout: 5))
        send.tap()
        app.alerts.buttons["Turn off"].tap()
        XCTAssertTrue(send.wait(for: \.isSelected, toEqual: true, timeout: 5))
    }

    @MainActor
    func testViewOnlyShowsReportSettingsWithoutSaving() throws {
        let app = launch(extra: ["-viewerMode", "YES", "--settings-open", "reports", "--report-settings-fixture"])
        XCTAssertTrue(app.staticTexts["report-viewer-mode"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["report-timezone-link"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["report-timezone-link"].isEnabled)
        XCTAssertFalse(app.buttons["report-save"].exists)
        XCTAssertFalse(app.buttons["report-schedule-link"].exists)
    }

    // MARK: - Main screen

    @MainActor
    func testConnectedMainScreenHasFourCardsAndFooter() throws {
        let app = launch()
        XCTAssertTrue(app.buttons["sync-status-details"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings-upload-history"].exists)
        XCTAssertFalse(app.buttons["settings-connect-server"].exists)
        for id in ["settings-notifications-link", "settings-data-link", "settings-account-link",
                   "settings-privacy-policy", "settings-support"] {
            scrollToElement(app.buttons[id], in: app)
            XCTAssertTrue(app.buttons[id].exists, id)
        }
        XCTAssertTrue(app.staticTexts["settings-version"].exists || app.otherElements["settings-version"].exists
                      || app.descendants(matching: .any)["settings-version"].exists)
        app.terminate()
    }

    @MainActor
    func testUnconnectedMainScreenLeadsWithConnectCallToAction() throws {
        let app = launch(connected: false)
        let connect = app.buttons["settings-connect-server"]
        XCTAssertTrue(connect.waitForExistence(timeout: 5))
        XCTAssertTrue(connect.isHittable)
        connect.tap()
        XCTAssertTrue(app.navigationBars["Account & server"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["https://health.example.com"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.secureTextFields["your-secret-key"].exists)
        XCTAssertTrue(app.buttons["settings-test-connection"].exists)
        app.terminate()
    }

    @MainActor
    func testUploadHistoryRowOpensEntryScreen() throws {
        let app = launch()
        let row = app.buttons["settings-upload-history"]
        scrollToElement(row, in: app)
        row.tap()
        XCTAssertTrue(app.navigationBars["Upload data again"].waitForExistence(timeout: 5))
        app.terminate()
    }

    // MARK: - Data

    @MainActor
    func testDataScreenKeepsEveryUploadControl() throws {
        let app = launch()
        openSettingsDestination("settings-data-link", in: app)
        XCTAssertTrue(app.navigationBars["What to upload"].waitForExistence(timeout: 5))
        for label in ["Vital signs", "Activity", "Sleep", "Other metrics", "Sync workouts",
                      "Heart rate timeline", "GPS route", "Background sync", "Sync on launch"] {
            let control = self.toggle(label, in: app)
            scrollToElement(control, in: app)
            XCTAssertTrue(control.exists, label)
        }
        let frequency = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "Sync frequency", "Every")).firstMatch
        scrollToElement(frequency, in: app)
        XCTAssertTrue(frequency.exists)
        app.terminate()
    }

    // MARK: - Account & server

    @MainActor
    func testAccountScreenShowsConnectionAccountAndSignOut() throws {
        let app = launch()
        openSettingsDestination("settings-account-link", in: app)
        XCTAssertTrue(app.navigationBars["Account & server"].waitForExistence(timeout: 5))
        let identity = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Logged in as")).firstMatch
        XCTAssertTrue(identity.waitForExistence(timeout: 5))
        let signOut = app.buttons["settings-sign-out"]
        scrollToElement(signOut, in: app)
        signOut.tap()
        let alert = app.alerts["Sign out?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.buttons["Sign out"].exists)
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertTrue(signOut.exists)
        app.terminate()
    }

    // MARK: - Notifications: a path to every action

    @MainActor
    func testReportsScreenLoadsFixtureAndSavesLanguage() throws {
        let app = launch(extra: ["--report-settings-fixture", "--settings-open", "reports"])
        XCTAssertTrue(app.navigationBars["Reports & language"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["report-timezone-link"].waitForExistence(timeout: 5))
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
        XCTAssertTrue(app.staticTexts["report-save-status"].waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        app.terminate()
    }

    @MainActor
    func testReportsTimeZonePickerSearches() throws {
        let app = launch(extra: ["--report-settings-fixture", "--settings-open", "reports"])
        app.buttons["report-timezone-link"].tap()
        XCTAssertTrue(app.navigationBars["Time zone"].waitForExistence(timeout: 5))
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("tokyo")
        let row = app.buttons["timezone-Asia/Tokyo"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let link = app.buttons["report-timezone-link"]
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        let changed = expectation(for: NSPredicate(format: "label CONTAINS %@", "Asia/Tokyo"), evaluatedWith: link)
        wait(for: [changed], timeout: 5)
        XCTAssertTrue(app.buttons["report-save"].isEnabled)
        app.terminate()
    }

    @MainActor
    func testReportsScreenIsDisabledWithoutServer() throws {
        let app = launch(connected: false, extra: ["--settings-open", "reports"])
        XCTAssertTrue(app.navigationBars["Reports & language"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["report-not-configured"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["report-save"].isEnabled)
        app.terminate()
    }

    @MainActor
    func testNotificationsListsEveryAction() throws {
        let app = launch()
        openSettingsDestination("settings-notifications-link", in: app)
        XCTAssertTrue(app.navigationBars["Notifications"].waitForExistence(timeout: 5))
        XCTAssertTrue(toggle("Notify on sync", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(toggle("Morning & check-in pushes", in: app).exists)
        let preferences = app.buttons["notification-preferences-link"]
        scrollToElement(preferences, in: app)
        preferences.tap()
        XCTAssertTrue(app.navigationBars["Notification preferences"].waitForExistence(timeout: 5))
        app.terminate()
    }

    @MainActor
    func testNotificationPreferencesLinkIsHiddenWithoutServer() throws {
        let app = launch(connected: false)
        openSettingsDestination("settings-notifications-link", in: app)
        XCTAssertTrue(toggle("Notify on sync", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["notification-preferences-link"].exists)
        app.terminate()
    }

    /// A launch argument such as `-notifyOnSync YES` lives in the argument
    /// domain and would mask the app's own writes, so the round trips below
    /// start from the default (off) and use the permission fixture.
    @MainActor
    func testNotifyOnSyncCanBeTurnedOnAndOff() throws {
        let app = launch(extra: ["--notification-permission-granted-fixture"], writable: true)
        openSettingsDestination("settings-notifications-link", in: app)
        let control = toggle("Notify on sync", in: app)
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        // Earlier runs on the same simulator may have left the setting on.
        if isOn(control) { control.tap(); waitForState(control, on: false) }
        control.tap()
        waitForState(control, on: true)
        control.tap()
        waitForState(control, on: false)
        app.terminate()
    }

    @MainActor
    func testPushCanBeEnabledAndDisabled() throws {
        let app = launch(extra: ["--notification-permission-granted-fixture"], writable: true)
        openSettingsDestination("settings-notifications-link", in: app)
        let control = toggle("Morning & check-in pushes", in: app)
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        // Earlier runs on the same simulator may have left the setting on.
        if isOn(control) { control.tap(); waitForState(control, on: false) }
        control.tap()
        waitForState(control, on: true)
        control.tap()
        waitForState(control, on: false)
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
            let app = launch(extra: ["-morningPushEnabled", "YES", "--push-server-status-fixture", fixture])
            openSettingsDestination("settings-notifications-link", in: app)
            let note = app.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(note.waitForExistence(timeout: 5), fixture)
            XCTAssertEqual(note.label, text)
            app.terminate()
        }
    }

    // MARK: - Diagnostics

    @MainActor
    func testFiveTapsOnVersionOpenDiagnostics() throws {
        let app = launch(connected: false)
        let version = app.descendants(matching: .any)["settings-version"].firstMatch
        scrollToElement(version, in: app)
        for _ in 0..<5 { version.tap() }
        XCTAssertTrue(app.navigationBars["Diagnostics"].waitForExistence(timeout: 5))
        app.terminate()
    }
}
