import XCTest

final class InsightParityUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testInsightDestinationsAndEnergyHistory() throws {
        let app = launch()
        let ai = reveal("ai-insight-overall", app)
        XCTAssertEqual(ai.value as? String, "Expanded")
        XCTAssertTrue(element("ai-insight-details-overall", app).exists)
        capture("Today insights", app)
        ai.tap()
        XCTAssertFalse(element("ai-insight-details-overall", app).exists)
        ai.tap()
        XCTAssertTrue(element("ai-insight-details-overall", app).exists)
        let server = reveal("server-insight-overall", app)
        XCTAssertFalse(element("server-insight-details-overall", app).exists)
        XCTAssertEqual(server.value as? String, "Collapsed")
        XCTAssertLessThan(ai.frame.maxY, server.frame.minY)
        capture("AI above collapsed server", app)
        server.tap()
        XCTAssertTrue(element("server-insight-details-overall", app).exists)
        reveal("insight-domain-sleep", app).tap()
        XCTAssertTrue(element("domain-hero-sleep", app).appears(timeout: 5))
        XCTAssertTrue(element("domain-hero-sleep", app).isHittable)
        capture("Sleep top", app)
        reveal("ai-insight-sleep", app)
        XCTAssertTrue(element("ai-insight-details-sleep", app).exists)
        reveal("server-insight-sleep", app).tap()
        XCTAssertTrue(element("server-insight-details-sleep", app).exists)
        capture("Sleep insights", app)
        app.tabBars.buttons["Today"].tap()
        reveal("insight-domain-recovery", app).tap()
        XCTAssertTrue(element("domain-hero-recovery", app).appears(timeout: 5))
        XCTAssertTrue(element("domain-hero-recovery", app).isHittable)
        capture("Recovery top", app)
        reveal("ai-insight-recovery", app)
        capture("Recovery insights", app)
        app.navigationBars.buttons.firstMatch.tap()
        reveal("insight-domain-energy", app).tap()
        XCTAssertTrue(element("energy-current", app).appears(timeout: 5))
        XCTAssertTrue(element("energy-current", app).isHittable)
        capture("Energy top", app)
        reveal("ai-insight-energy", app)
        XCTAssertTrue(element("ai-insight-details-energy", app).exists)
        capture("Energy insights", app)
        reveal("energy-history-details", app).tap()
        reveal("energy-history-2026-09-24", app)
        XCTAssertTrue(element("energy-history-2026-09-24", app).label.contains("-12"))
        capture("Energy history", app)
        app.terminate()
    }

    @MainActor
    func testRingAndSectionScreensInBothThemes() throws {
        let app = launch(theme: nil)
        XCTAssertTrue(element("today-ring-sleep", app).appears(timeout: 5))
        inBothThemes { theme in
            XCTAssertTrue(element("today-ring-energy", app).isHittable)
            XCTAssertTrue(element("today-ring-recovery", app).isHittable)
            capture("Today top \(theme)", app)
        }
        element("today-ring-sleep", app).tap()
        checkDomainTop("domain-hero-sleep", insight: "ai-insight-sleep", name: "Sleep", app)
        app.tabBars.buttons["Today"].tap()
        element("today-ring-recovery", app).tap()
        checkDomainTop("domain-hero-recovery", insight: "ai-insight-recovery", name: "Recovery", app)
        app.navigationBars.buttons.firstMatch.tap()
        element("today-ring-energy", app).tap()
        checkDomainTop("energy-current", insight: "ai-insight-energy", name: "Energy", app)

        app.tabBars.buttons["Trends"].tap()
        for (key, title) in [("recovery", "Recovery"), ("activity", "Activity"), ("cardio", "Cardio")] {
            let row = app.buttons["trends-section-\(key)"]
            scrollToElement(row, in: app, scrollView: app.scrollViews["trends-scroll"])
            row.tap()
            XCTAssertTrue(element("domain-hero-\(key)", app).appears(timeout: 5))
            XCTAssertTrue(app.staticTexts[title].firstMatch.exists)
            inBothThemes { capture("\(title) landscape \($0)", app) }
            app.navigationBars.buttons.firstMatch.tap()
        }
        app.terminate()
    }

    @MainActor
    private func checkDomainTop(_ hero: String, insight: String, name: String, _ app: XCUIApplication) {
        XCTAssertTrue(element(hero, app).appears(timeout: 5))
        inBothThemes { theme in
            XCTAssertTrue(element(insight, app).isHittable)
            capture("\(name) top \(theme)", app)
        }
    }

    @MainActor
    func testMissingMetricsAndAIStates() throws {
        for state in ["disabled", "generating"] {
            let app = launch(extra: ["--insights-missing-values", "--insights-\(state)"])
            XCTAssertTrue(element("today-ring-energy", app).appears(timeout: 5))
            // No briefing values: energy and recovery show a dash, never 0; sleep
            // falls back to the latest night with its date (#59).
            XCTAssertEqual(element("today-ring-energy", app).value as? String, "—")
            XCTAssertEqual(element("today-ring-recovery", app).value as? String, "—")
            XCTAssertEqual(element("today-ring-sleep", app).label, "Sleep · Sep 25")
            XCTAssertEqual(element("today-ring-sleep", app).value as? String, "8h 20m")
            XCTAssertFalse(element("ai-insight-overall", app).exists)
            XCTAssertEqual(app.staticTexts["AI insight is updating"].exists, state == "generating")
            capture("Missing metrics AI \(state)", app)
            // Without AI the server insight opens by itself. The same rule for
            // the other sections is covered by `InsightDisclosureTests`.
            XCTAssertEqual(reveal("server-insight-overall", app).value as? String, "Expanded")
            XCTAssertTrue(element("server-insight-details-overall", app).exists)
            app.terminate()
        }
        let app = launch(extra: ["--insights-server-unavailable"])
        XCTAssertTrue(element("server-insight-overall", app).appears(timeout: 5))
        XCTAssertFalse(element("today-ring-energy", app).exists)
        // The failed briefing is visible with a retry instead of vanishing.
        XCTAssertTrue(app.buttons["dashboard-error-retry"].appears(timeout: 5))
        XCTAssertTrue(app.buttons["today-sync-status"].exists)
        capture("Briefing unavailable", app)
        app.terminate()
    }

    @MainActor
    func testLongInsightCanExpandAndCollapse() throws {
        let app = launch(locale: "ru", extra: ["--insights-long-text"])
        let summary = reveal("server-insight-overall", app)
        let collapsedHeight = summary.frame.height
        summary.tap()
        let expanded = element("server-insight-details-overall", app)
        XCTAssertTrue(expanded.appears(timeout: 3))
        XCTAssertGreaterThan(expanded.frame.height, collapsedHeight)
        capture("Long server insight expanded", app)
        summary.tap()
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            abs(summary.frame.height - collapsedHeight) < 2
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 3), .completed)
        XCTAssertFalse(expanded.exists)
        capture("Long server insight collapsed", app)
        app.terminate()
    }

    @MainActor
    func testRussianLargeTextInBothThemes() throws {
        let app = launch(locale: "ru", theme: nil,
                         extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        XCTAssertTrue(element("today-ring-energy", app).appears(timeout: 5))
        inBothThemes { capture("Today large \($0)", app) }
        XCTAssertTrue(reveal("server-insight-overall", app).label.contains("Инсайт сервера"))
        reveal("ai-insight-overall", app)
        inBothThemes { capture("Today insight large \($0)", app) }
        reveal("insight-domain-energy", app).tap()
        XCTAssertTrue(app.staticTexts["Энергия"].firstMatch.appears(timeout: 5))
        XCTAssertTrue(element("energy-current", app).appears(timeout: 5))
        inBothThemes { capture("Energy top large \($0)", app) }
        reveal("ai-insight-energy", app)
        inBothThemes { capture("Energy insight large \($0)", app) }

        app.tabBars.buttons["Сон"].tap()
        XCTAssertTrue(element("domain-hero-sleep", app).appears(timeout: 5))
        inBothThemes { capture("Sleep large \($0)", app) }
        reveal("ai-insight-sleep", app)
        XCTAssertTrue(element("ai-insight-details-sleep", app).exists)
        reveal("server-insight-sleep", app).tap()
        XCTAssertTrue(element("server-insight-details-sleep", app).exists)
        inBothThemes { capture("Sleep expanded large \($0)", app) }
        app.terminate()
    }

    @MainActor
    func testEmptySleepKeepsInsight() throws {
        let app = launch(extra: ["--insights-empty-sleep"])
        app.tabBars.buttons["Sleep"].tap()
        XCTAssertTrue(app.staticTexts["No sleep data yet."].appears(timeout: 5))
        XCTAssertFalse(element("domain-hero-sleep", app).exists)
        XCTAssertTrue(element("server-insight-sleep", app).exists)
        capture("Empty sleep", app)
        app.terminate()
    }

    @MainActor
    func testSerbianLight() throws {
        let app = launch(locale: "sr")
        XCTAssertTrue(reveal("server-insight-overall", app).label.contains("Uvid servera"))
        reveal("ai-insight-overall", app)
        capture("Today sr", app)
        reveal("insight-domain-energy", app).tap()
        XCTAssertTrue(app.staticTexts["Energija"].firstMatch.appears(timeout: 5))
        XCTAssertTrue(element("energy-current", app).appears(timeout: 5))
        capture("Energy top sr", app)
        reveal("ai-insight-energy", app)
        capture("Energy sr", app)
        app.terminate()
    }

    @MainActor
    func testServerInsightReplacesFailedAIInOverallAndEveryDomain() throws {
        let app = launch(extra: ["--insights-failed"])
        let server = reveal("server-insight-overall", app)
        XCTAssertTrue(app.staticTexts["AI insight is unavailable."].exists)
        XCTAssertFalse(element("ai-insight-overall", app).exists)
        XCTAssertEqual(server.value as? String, "Expanded")
        XCTAssertTrue(element("server-insight-details-overall", app).exists)
        capture("AI fallback", app)
        server.tap()
        XCTAssertFalse(element("server-insight-details-overall", app).exists)
        server.tap()
        XCTAssertTrue(element("server-insight-details-overall", app).exists)
        for slot in ["sleep", "recovery", "energy"] {
            app.tabBars.buttons["Today"].tap()
            reveal("insight-domain-\(slot)", app).tap()
            let domainServer = reveal("server-insight-\(slot)", app)
            XCTAssertEqual(domainServer.value as? String, "Expanded")
            XCTAssertTrue(element("server-insight-details-\(slot)", app).exists)
            XCTAssertFalse(element("ai-insight-\(slot)", app).exists)
            capture("Server fallback \(slot)", app)
            if slot != "sleep" { app.navigationBars.buttons.firstMatch.tap() }
        }
        app.terminate()
    }

    @MainActor
    private func launch(locale: String = "en", theme: String? = "light", extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--insights-fixture", "-AppleLanguages", "(\(locale))", "-AppleLocale", locale] + extra
        if let theme { app.launchArguments.append("--ui-test-force-\(theme)-mode") }
        launchTestApplication(app)
        return app
    }

    @MainActor
    private func element(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor @discardableResult
    private func reveal(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        scrollToElement(element(id, app), in: app)
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
