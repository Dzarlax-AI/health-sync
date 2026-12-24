import XCTest

extension XCUIElement {
    /// `waitForExistence` polls once a second and never returns in less than
    /// one, even for an element that is already there. Check first.
    @MainActor
    func appears(timeout: TimeInterval) -> Bool {
        exists || waitForExistence(timeout: timeout)
    }
}

extension XCTestCase {
    @MainActor
    func launchTestApplication(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        if !app.launchArguments.contains("--ui-test-mode") {
            app.launchArguments.append("--ui-test-mode")
        }
        let cleanup: @Sendable () async throws -> Void = {
            await MainActor.run {
                let application = XCUIApplication()
                if application.state != .notRunning { application.terminate() }
            }
        }
        addTeardownBlock(cleanup)
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10),
                      "Test application did not reach the foreground", file: file, line: line)
    }

    /// Runs `body` in the light and dark appearance of the same launch, instead
    /// of launching once per theme. The app must not be pinned to a theme.
    @MainActor
    func inBothThemes(_ body: (_ theme: String) throws -> Void) rethrows {
        addTeardownBlock { await MainActor.run { XCUIDevice.shared.appearance = .light } }
        // Each switch takes about two seconds: start from the current one.
        let dark = XCUIDevice.shared.appearance == .dark
        try body(dark ? "dark" : "light")
        XCUIDevice.shared.appearance = dark ? .light : .dark
        try body(dark ? "light" : "dark")
    }

    /// Keep gestures inside content, and recover when a previous gesture moved
    /// the target above the viewport. Whole-app swipes can start on fixed chrome.
    @MainActor @discardableResult
    func scrollToElement(_ element: XCUIElement, in app: XCUIApplication,
                         scrollView: XCUIElement? = nil, fullyVisible: Bool = false,
                         file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let scroll = scrollView ?? app.scrollViews.allElementsBoundByIndex.first(where: { $0.isHittable })
            ?? app.scrollViews.firstMatch
        guard scroll.appears(timeout: 5) else {
            XCTFail("Missing scroll view for \(element)", file: file, line: line)
            return element
        }
        // Full-bleed screens (Today hides its navigation bar) run the scroll
        // view under the status bar. A drag that starts there belongs to the
        // system, so upward scrolls must start below it.
        let statusBar = XCUIApplication(bundleIdentifier: "com.apple.springboard").statusBars.firstMatch
        // The status bar of an iPhone SE is only 20 points high, and a drag
        // from just below it still opens the system search.
        let systemTop = max(60, statusBar.exists ? statusBar.frame.maxY : 0)
        var unknownFrameSteps = 0
        // On a small screen a fast drag can jump over the target in both
        // directions forever. After the first miss only slow drags follow.
        var wasBelow: Bool?
        var overshot = false
        for _ in 0..<30 {
            var viewport = scroll.frame.intersection(app.frame)
            let navigation = app.navigationBars.firstMatch
            let top = max(viewport.minY, systemTop, navigation.exists ? navigation.frame.maxY : 0)
            viewport = CGRect(x: viewport.minX, y: top, width: viewport.width,
                              height: max(0, viewport.maxY - top))
            let tabs = app.tabBars.firstMatch
            // A sheet covers the tab bar, and its content reaches the bottom.
            if tabs.exists, tabs.buttons.firstMatch.isHittable {
                viewport.size.height = max(0, min(viewport.maxY, tabs.frame.minY) - viewport.minY)
            }
            viewport = viewport.insetBy(dx: 8, dy: 8)
            guard viewport.width > 0, viewport.height > 0 else {
                XCTFail("No visible scroll viewport", file: file, line: line)
                return element
            }
            let frame = element.exists ? element.frame : .zero
            let hasFrame = !frame.isEmpty && !frame.isNull
            if hasFrame && element.isHittable &&
                (fullyVisible ? viewport.contains(frame) : viewport.contains(CGPoint(x: frame.midX, y: frame.midY))) {
                return element
            }
            // SwiftUI may omit offscreen frames. Search toward the top first
            // in that case, then downward, rather than assuming it is below us.
            if !hasFrame { unknownFrameSteps += 1 }
            let movingDown = hasFrame ? frame.midY >= viewport.midY : unknownFrameSteps > 10
            let distance = min(viewport.height * 0.55,
                               max(60, hasFrame ? abs(frame.midY - viewport.midY) : viewport.height * 0.5))
            let startY = movingDown ? viewport.maxY - 10 : viewport.minY + 10
            let endY = startY + (movingDown ? -distance : distance)
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: viewport.midX, dy: startY))
            let end = origin.withOffset(CGVector(dx: viewport.midX, dy: endY))
            // Above about 500 points a second the list coasts on, and the test
            // waits two more seconds for it. Coasting pays off only when the
            // target is screens away.
            if hasFrame {
                if let wasBelow, wasBelow != movingDown { overshot = true }
                wasBelow = movingDown
            }
            let far = hasFrame && !overshot && abs(frame.midY - viewport.midY) > viewport.height * 1.5
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: far ? 3_000 : 400,
                        thenHoldForDuration: far ? 0 : 0.1)
        }
        XCTFail("Cannot reach \(element)", file: file, line: line)
        return element
    }

    /// Scrolls the Settings main screen to a navigation card and opens it.
    /// Identifiers: `settings-data-link`, `settings-notifications-link`,
    /// `settings-account-link`, `settings-upload-history`.
    @MainActor
    func openSettingsDestination(_ identifier: String, in app: XCUIApplication,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let link = app.buttons[identifier]
        XCTAssertTrue(link.appears(timeout: 5), "Missing \(identifier)", file: file, line: line)
        scrollToElement(link, in: app)
        link.tap()
    }
}
