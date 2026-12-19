import XCTest

final class AppStorePreparationUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    /// Russian has the longest strings. The titles in every language are
    /// checked by `UITextLocalizationTests`.
    @MainActor
    func testPrivacyAndSupportWithoutServer() {
        let app = launch(locale: "ru", dark: true)
        app.tabBars.buttons["Настройки"].tap()
        let privacyLink = app.buttons["settings-privacy-policy"]
        scrollToElement(privacyLink, in: app)
        privacyLink.tap()
        XCTAssertTrue(app.navigationBars["Политика конфиденциальности"].appears(timeout: 5))
        XCTAssertTrue(app.staticTexts["Доступ к Apple Health"].exists)
        capture("qa-privacy-ru-top", app)
        let storage = app.staticTexts["Хранение и удаление на сервере"]
        scrollToElement(storage, in: app, fullyVisible: true)
        XCTAssertTrue(storage.isHittable)
        let supportLink = app.buttons["Настройка и поддержка"]
        scrollToElement(supportLink, in: app)
        supportLink.tap()
        XCTAssertTrue(app.navigationBars["Настройка и поддержка"].appears(timeout: 5))
        scrollToElement(app.staticTexts["Обращение за помощью"], in: app, fullyVisible: true)
        let project = app.descendants(matching: .any)["support-project-link"].firstMatch
        scrollToElement(project, in: app)
        XCTAssertTrue(project.isHittable)
        capture("qa-support-ru", app)
        app.terminate()
    }

    @MainActor
    func testPrivacyAtAccessibilityTextSize() {
        let app = launch(locale: "en", dark: true, largeText: true)
        app.tabBars.buttons["Settings"].tap()
        let privacy = app.buttons["settings-privacy-policy"]
        scrollToElement(privacy, in: app)
        privacy.tap()
        XCTAssertTrue(app.navigationBars["Privacy policy"].appears(timeout: 5))
        capture("qa-privacy-accessibility-top", app)
        let section = app.staticTexts["General wellness"]
        let article = app.scrollViews["privacy-policy-scroll"]
        XCTAssertTrue(article.exists)
        // At the largest text size each policy section spans multiple screens.
        for _ in 0..<20 where !section.isHittable {
            article.swipeUp(velocity: .fast)
        }
        scrollToElement(section, in: app, scrollView: article, fullyVisible: true)
        XCTAssertTrue(section.isHittable)
        capture("qa-privacy-accessibility-bottom", app)
        app.terminate()
    }

    @MainActor
    func testCaptureEnglishStoreScreenshotsLight() { captureStoreScreenshots(dark: false) }

    @MainActor
    func testCaptureEnglishStoreScreenshotsDark() { captureStoreScreenshots(dark: true) }

    @MainActor
    private func captureStoreScreenshots(dark: Bool) {
        let app = launch(locale: "en", dark: dark)
        let prefix = "store-en-\(dark ? "dark" : "light")"
        XCTAssertTrue(app.buttons["today-ring-sleep"].appears(timeout: 5))
        capture("\(prefix)-01-today", app)
        app.tabBars.buttons["Sleep"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["domain-hero-sleep"].firstMatch.appears(timeout: 5))
        capture("\(prefix)-02-sleep", app)
        scrollToElement(app.staticTexts["Sleep structure"].firstMatch, in: app)
        capture("\(prefix)-03-sleep-stages", app)
        app.tabBars.buttons["Trends"].tap()
        XCTAssertTrue(app.staticTexts["readiness-summary-title"].appears(timeout: 5))
        capture("\(prefix)-04-trends", app)
        app.tabBars.buttons["Metrics"].tap()
        let metric = app.buttons["metric-row-active_energy"]
        scrollToElement(metric, in: app)
        capture("\(prefix)-05-metrics", app)
        metric.tap()
        XCTAssertTrue(app.scrollViews["metric-detail-active_energy"].appears(timeout: 5))
        XCTAssertTrue(app.staticTexts["metric-chart-unit"].appears(timeout: 5))
        capture("\(prefix)-06-metric-history", app)
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["settings-privacy-policy"].appears(timeout: 5))
        capture("\(prefix)-07-settings", app)
        let privacy = app.buttons["settings-privacy-policy"]
        scrollToElement(privacy, in: app)
        privacy.tap()
        XCTAssertTrue(app.navigationBars["Privacy policy"].appears(timeout: 5))
        capture("\(prefix)-08-privacy", app)
        app.terminate()
    }

    @MainActor
    private func launch(locale: String, dark: Bool, largeText: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-mode", "--insights-fixture", "--charts-fixture", "--metrics-fixture",
                               dark ? "--ui-test-force-dark-mode" : "--ui-test-force-light-mode",
                               "-AppleLanguages", "(\(locale))", "-AppleLocale", locale,
                               "-serverURL", "", "-notifyOnSync", "NO"]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        launchTestApplication(app)
        return app
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
