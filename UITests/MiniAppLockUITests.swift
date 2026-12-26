import XCTest
import notify

/// Checks when the host shows, hides and asks. A Debug build answers in place of
/// iOS, so this proves nothing about Face ID, the passcode or signing.
@MainActor
final class MiniAppLockUITests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "com.jibunkit.app")
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private var value: XCUIElement { app.staticTexts["counter.value"] }
    private var unlock: XCUIElement { app.buttons["lock.unlock"] }

    override func setUpWithError() throws { continueAfterFailure = false }

    /// Answers the Debug stand-in for the system prompt.
    private func confirmOwner() {
        Thread.sleep(forTimeInterval: 1.5)
        notify_post("com.jibunkit.debug.unlock")
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
        element.tap()
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func showList() {
        if app.buttons["management.open"].waitForExistence(timeout: 2) { return }
        tap(app.buttons["miniapp.back-to-list"])
        XCTAssertTrue(app.buttons["management.open"].waitForExistence(timeout: 5))
    }

    private func setLock(_ locked: Bool) {
        showList()
        tap(app.buttons["management.open"])
        let toggle = app.switches["management.lock.counter"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), app.debugDescription)
        let expected = locked ? "1" : "0"
        if toggle.value as? String != expected {
            toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
            confirmOwner()
        }
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 10), .completed, app.debugDescription)
        capture("lock-management-\(expected)")
        tap(app.buttons["Close"])
    }

    /// Locked, without the mini app's content, until the owner is confirmed.
    private func expectLockedThenUnlock(_ step: String) {
        XCTAssertTrue(unlock.waitForExistence(timeout: 10), "\(step): \(app.debugDescription)")
        XCTAssertFalse(value.exists, step)
        capture("lock-\(step)")
        confirmOwner()
        XCTAssertTrue(value.waitForExistence(timeout: 10), "\(step): \(app.debugDescription)")
        XCTAssertFalse(unlock.exists, step)
        capture("unlocked-\(step)")
    }

    func testLockedMiniAppAsksOnEveryWayIn() throws {
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-JibunKitSimulatedUnlock", "YES"]
        app.launch()
        setLock(true)

        tap(app.buttons["miniapp.counter"])
        expectLockedThenUnlock("list")

        // Leaving the mini app locks it.
        tap(app.buttons["miniapp.back-to-list"])
        tap(app.buttons["miniapp.counter"])
        expectLockedThenUnlock("reopened")

        // The app switcher shows the cover. Coming straight back doesn't ask.
        let bottom = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.999))
        bottom.press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)),
                     withVelocity: .slow, thenHoldForDuration: 1)
        Thread.sleep(forTimeInterval: 1)
        capture("app-switcher")
        app.activate()
        XCTAssertTrue(value.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(unlock.exists)

        // Leaving JibunKit locks it.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        app.activate()
        expectLockedThenUnlock("returned")

        // A link to it, after the process ended.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        app.terminate()
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "jibunkit://mini-app/counter")))
        // This launch has no stand-in: iOS asks, and nobody answers.
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        Thread.sleep(forTimeInterval: 3)
        XCTAssertFalse(value.exists, app.debugDescription)
        capture("lock-cold-link")

        app.terminate()
        app.launch()
        expectLockedThenUnlock("relaunched")

        // Another mini app isn't affected.
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "jibunkit://mini-app/reminder")))
        XCTAssertTrue(app.buttons["miniapp.back-to-list"].waitForExistence(timeout: 10))
        XCTAssertFalse(unlock.waitForExistence(timeout: 2))

        setLock(false)
        tap(app.buttons["miniapp.counter"])
        XCTAssertTrue(value.waitForExistence(timeout: 10))
        XCTAssertFalse(unlock.exists)
    }
}
