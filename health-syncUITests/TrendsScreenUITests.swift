import XCTest

/// Renders the Trends tab from a synthetic server screen (`TEST_TRENDS_SCREEN`) and captures screenshots.
final class TrendsScreenUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor func testTrendsScreenRuInBothThemes() throws { try run(name: "ru", extra: []) }
    @MainActor func testTrendsScreenRuLargeType() throws {
        try run(name: "ru-axl", extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
    }

    @MainActor
    private func run(name: String, extra: [String]) throws {
        let app = XCUIApplication()
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "trends_v10_ru", withExtension: "json"))
        app.launchEnvironment["TEST_TRENDS_SCREEN"] = try String(contentsOf: file, encoding: .utf8)
        app.launchArguments = ["--ui-test-mode", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"] + extra
        launchTestApplication(app)
        let tab = app.tabBars.buttons["Тренды"]
        XCTAssertTrue(tab.appears(timeout: 10))
        tab.tap()
        let headline = app.staticTexts["Восстановление: выше, чем в предыдущие 7 дн."].firstMatch
        XCTAssertTrue(headline.appears(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "−48 мин")).firstMatch.appears(timeout: 5))
        inBothThemes { capture("trends-\(name)-1-top-\($0)", app) }
        let comparisonScroll = app.scrollViews["trends-scroll"]
        let energyRow = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ OR label BEGINSWITH %@", "screen-comparison-energy", "Энергия к концу дня")).firstMatch
        var swipes = 0
        while !energyRow.exists && swipes < 4 { comparisonScroll.swipeUp(); swipes += 1 }
        XCTAssertTrue(energyRow.appears(timeout: 3), "energy comparison row should render")
        inBothThemes { capture("trends-\(name)-1b-comparison-\($0)", app) }
        comparisonScroll.swipeUp()
        inBothThemes { capture("trends-\(name)-1c-comparison-\($0)", app) }
        // Rows are links, so they surface by their VoiceOver label rather than the identifier.
        for label in ["Шаги, Сейчас 6\u{00A0}120", "Минуты упражнений, Раньше 24 мин, Мало данных"] {
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch.appears(timeout: 3), "comparison row \(label) should render")
        }
        let scroll = app.scrollViews["trends-scroll"]
        for step in 2...4 {
            scroll.swipeUp()
            scroll.swipeUp()
            inBothThemes { capture("trends-\(name)-\(step)-scrolled-\($0)", app) }
        }
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
