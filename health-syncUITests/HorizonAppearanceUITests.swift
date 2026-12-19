import XCTest

final class HorizonAppearanceUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testRussianScreensInBothThemes() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--insights-fixture", "--charts-fixture",
                               "-AppleLanguages", "(ru)", "-AppleLocale", "ru"]
        launchTestApplication(app)
        XCTAssertTrue(app.scrollViews["today-scroll"].appears(timeout: 5))
        let sleepGauge = app.buttons["today-ring-sleep"]
        inBothThemes { theme in
            // Without a sleep score the ring shows the latest night, dated (#59).
            XCTAssertTrue(sleepGauge.label.hasPrefix("Сон за ночь"), sleepGauge.label)
            XCTAssertEqual(sleepGauge.value as? String, "8 ч 20 мин")
            XCTAssertEqual(app.staticTexts["today-ring-caption-sleep"].label, "Сон за ночь · 25 сент.")
            capture("Horizon Today \(theme)", app)
        }
        app.tabBars.buttons["Сон"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["domain-hero-sleep"].firstMatch.appears(timeout: 5))
        inBothThemes { capture("Horizon Sleep \($0)", app) }
        let structure = app.staticTexts["Структура сна"].firstMatch
        scrollToElement(structure, in: app, scrollView: app.scrollViews["sleep-scroll"])
        inBothThemes { theme in
            XCTAssertTrue(structure.isHittable)
            capture("Horizon Sleep structure \(theme)", app)
        }
        app.tabBars.buttons["Тренды"].tap()
        XCTAssertTrue(app.staticTexts["readiness-summary-title"].appears(timeout: 5))
        inBothThemes { capture("Horizon Trends \($0)", app) }
        let lastRow = app.staticTexts["Кардио"].firstMatch
        scrollToElement(lastRow, in: app, scrollView: app.scrollViews["trends-scroll"], fullyVisible: true)
        inBothThemes { theme in
            XCTAssertTrue(lastRow.isHittable)
            XCTAssertLessThanOrEqual(lastRow.frame.maxY, app.tabBars.firstMatch.frame.minY)
            capture("Horizon Trends bottom \(theme)", app)
        }
        app.terminate()
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
