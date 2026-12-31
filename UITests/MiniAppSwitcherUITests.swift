import XCTest

@MainActor
final class MiniAppSwitcherUITests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "com.jibunkit.app")

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
        element.tap()
    }

    private func swipeUpToClose(_ card: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(card.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
        let start = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        let end = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    private func dragHorizontally(on card: XCUIElement, dx: CGFloat, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(card.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
        let start = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = start.withOffset(CGVector(dx: dx, dy: 0))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    private func waitUntilCentered(_ card: XCUIElement, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        let targetX = app.frame.midX
        while Date() < deadline {
            if card.exists, abs(card.frame.midX - targetX) < 60 {
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTFail(
            "Expected card to be centered near \(targetX), got frame \(card.frame). \(app.debugDescription)",
            file: file,
            line: line
        )
    }

    private func ensureHome() {
        if app.buttons["management.open"].waitForExistence(timeout: 2) { return }
        if app.buttons["switcher.home"].exists {
            app.buttons["switcher.home"].tap()
        } else if app.buttons["miniapp.back-to-list"].exists {
            app.buttons["miniapp.back-to-list"].tap()
            if app.buttons["switcher.home"].waitForExistence(timeout: 2) {
                app.buttons["switcher.home"].tap()
            }
        }
        XCTAssertTrue(app.buttons["management.open"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testSwitcherNavigationBackgroundTapSwapAndSwipeClose() {
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        ensureHome()

        // Default: tap returns to home, touch-and-hold opens the switcher.
        tap(app.buttons["miniapp.counter"])
        let back = app.buttons["miniapp.back-to-list"]
        XCTAssertTrue(back.waitForExistence(timeout: 10), app.debugDescription)
        back.tap()
        XCTAssertTrue(app.buttons["management.open"].waitForExistence(timeout: 10), app.debugDescription)

        // Open a second mini app so two cards exist in the switcher.
        tap(app.buttons["miniapp.reminder"])
        XCTAssertTrue(back.waitForExistence(timeout: 10), app.debugDescription)
        back.press(forDuration: 0.8)

        let reminderCard = app.buttons["switcher.card.reminder"]
        let counterCard = app.buttons["switcher.card.counter"]
        XCTAssertTrue(reminderCard.waitForExistence(timeout: 10), app.debugDescription)
        waitUntilCentered(reminderCard)

        // Swiping horizontally starting directly on the card window scrolls between cards.
        dragHorizontally(on: reminderCard, dx: -220)
        waitUntilCentered(counterCard)
        dragHorizontally(on: counterCard, dx: 220)
        waitUntilCentered(reminderCard)

        // Tapping empty space above the cards returns to the home launcher.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        XCTAssertTrue(app.buttons["management.open"].waitForExistence(timeout: 10), app.debugDescription)

        // Home bottom bar button reopens the switcher.
        tap(app.buttons["launcher.switcher.open"])
        XCTAssertTrue(reminderCard.waitForExistence(timeout: 10), app.debugDescription)
        tap(app.buttons["switcher.home"])
        XCTAssertTrue(app.buttons["management.open"].waitForExistence(timeout: 10), app.debugDescription)

        // Swap back button behavior: tap opens switcher, touch-and-hold returns home.
        tap(app.buttons["launcher.viewOptions"])
        tap(app.buttons["Tap: Switcher, Hold: Home"])

        tap(app.buttons["miniapp.counter"])
        XCTAssertTrue(back.waitForExistence(timeout: 10), app.debugDescription)
        back.tap()
        XCTAssertTrue(counterCard.waitForExistence(timeout: 10), app.debugDescription)

        // Reopen counter from switcher, then touch-and-hold to jump straight to home.
        counterCard.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 10), app.debugDescription)
        back.press(forDuration: 0.8)
        XCTAssertTrue(app.buttons["management.open"].waitForExistence(timeout: 10), app.debugDescription)

        // Swipe up both cards to close them; closing the last card returns to home.
        tap(app.buttons["launcher.switcher.open"])
        swipeUpToClose(counterCard)
        XCTAssertTrue(reminderCard.waitForExistence(timeout: 10), app.debugDescription)
        swipeUpToClose(reminderCard)
        XCTAssertTrue(app.buttons["management.open"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["launcher.switcher.open"].exists)

        // Restore default back button setting.
        tap(app.buttons["launcher.viewOptions"])
        tap(app.buttons["Tap: Home, Hold: Switcher"])
    }
}
