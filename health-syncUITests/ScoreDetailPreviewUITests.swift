import XCTest

final class ScoreDetailPreviewUITests: XCTestCase {
    @MainActor func testExternalScreens() throws {
        let env = ProcessInfo.processInfo.environment
        guard let energy = env["PREVIEW_ENERGY"], let recovery = env["PREVIEW_RECOVERY"] else {
            throw XCTSkip("Supply score preview payloads in the local test runner")
        }
        for (name, fixture) in [("energy", energy), ("recovery", recovery)] {
            let app = XCUIApplication()
            app.launchEnvironment["TEST_SCORE_PREVIEW"] = fixture
            app.launchArguments = ["--ui-test-mode", "--score-preview", "--ui-test-force-light-mode",
                                   "-AppleLanguages", "(ru)", "-AppleLocale", "ru"]
            launchTestApplication(app)
            XCTAssertTrue(app.staticTexts["score-headline"].waitForExistence(timeout: 5))
            capture(name, app)
            let gauge = app.descendants(matching: .any)["score-gauge"]
            let original = gauge.label
            if name == "energy" {
                let time = app.staticTexts["score-time"]
                let start = time.label
                let chart = app.descendants(matching: .any)["score-timeline"]
                chart.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
                XCTAssertNotEqual(start, time.label)
                XCTAssertEqual(gauge.label, original)
                capture(name + "-selected", app)
            }
            let control = app.segmentedControls.firstMatch
            control.buttons.element(boundBy: 1).tap()
            XCTAssertEqual(gauge.label, original)
            capture(name + "-yesterday", app)
            control.buttons.element(boundBy: 0).tap()
            let key = name == "energy" ? "energy" : "readiness"
            app.buttons["explanation-why-" + key].firstMatch.tap()
            let done = app.buttons["explanation-done"]
            XCTAssertTrue(done.waitForExistence(timeout: 3))
            XCTAssertTrue(app.descendants(matching: .any)["explanation-summary"].firstMatch.exists)
            capture(name + "-why", app)
            done.tap()
            let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.77))
            origin.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.22)))
            XCTAssertFalse(app.staticTexts["score-headline"].isHittable)
            capture(name + "-bottom", app)
            app.terminate()
        }
    }

    @MainActor func testPanelScreens() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["PREVIEW_SLEEP"] != nil else { throw XCTSkip("Supply catalog 9 fixtures locally") }
        for name in ["sleep", "activity", "cardio", "energy"] {
            let fixture = try XCTUnwrap(env["PREVIEW_" + name.uppercased()])
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(fixture.utf8)) as? [String: Any])
            let panels = json["panels"] as? [[String: Any]] ?? []
            let app = XCUIApplication()
            app.launchEnvironment["TEST_SCORE_PREVIEW"] = fixture
            app.launchArguments = ["--ui-test-mode", "--score-preview", "--ui-test-force-light-mode",
                                   "-AppleLanguages", "(ru)", "-AppleLocale", "ru"]
            launchTestApplication(app)
            if name == "activity", panels.isEmpty {
                XCTAssertTrue(app.descendants(matching: .any)["section-reading"].firstMatch.waitForExistence(timeout: 5))
                capture(name, app)
                app.terminate()
                continue
            }
            XCTAssertFalse(panels.isEmpty)
            for (index, panel) in panels.enumerated() {
                let key = try XCTUnwrap(panel["key"] as? String)
                let why = app.buttons["explanation-why-" + key].firstMatch
                XCTAssertTrue(why.waitForExistence(timeout: 5))
                if index == 0 { capture(name, app) }
                if !why.isHittable || why.frame.midY > app.frame.height * 0.73 {
                    let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.77))
                    origin.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.24)))
                    capture(index == 0 ? name + "-panels" : name + "-" + key, app)
                }
                if name == "energy" { capture(name + "-" + key + "-detail", app) }
                why.tap()
                let done = app.buttons["explanation-done"]
                XCTAssertTrue(done.waitForExistence(timeout: 3))
                XCTAssertTrue(app.descendants(matching: .any)["explanation-summary"].firstMatch.exists)
                capture((index == 0 ? name : name + "-" + key) + "-why", app)
                done.tap()
            }
            if name == "activity", let workouts = json["workouts"] as? [String: Any],
               let sessions = workouts["sessions"] as? [[String: Any]], sessions.count > 1 {
                let first = app.descendants(matching: .any)["workout-details-0"].firstMatch
                let second = app.descendants(matching: .any)["workout-details-1"].firstMatch
                XCTAssertTrue(first.exists)
                XCTAssertFalse(second.exists)
                let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.73))
                origin.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.4)))
                capture("activity-workouts", app)
                app.descendants(matching: .any)["workout-toggle-1"].firstMatch.tap()
                XCTAssertTrue(second.waitForExistence(timeout: 2))
                XCTAssertFalse(first.exists)
                capture("activity-earlier", app)
            }
            app.swipeUp()
            capture(name + "-bottom", app)
            app.terminate()
        }
    }

    @MainActor private func capture(_ title: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = title
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

