import XCTest
@testable import JibunKitCore

final class MiniAppSwitcherSessionsTests: XCTestCase {
    func testRecordOpenMovesToFrontAndDeduplicates() {
        let a = MiniAppID("alpha")
        let b = MiniAppID("beta")
        let c = MiniAppID("gamma")
        let invalid = MiniAppID("Invalid ID")

        var sessions = MiniAppSwitcherSessions()
        XCTAssertTrue(sessions.isEmpty)

        sessions.recordOpen(invalid)
        XCTAssertTrue(sessions.isEmpty)

        sessions.recordOpen(a)
        sessions.recordOpen(b)
        sessions.recordOpen(c)
        XCTAssertEqual(sessions.ids, [c, b, a])

        sessions.recordOpen(a)
        XCTAssertEqual(sessions.ids, [a, c, b])
    }

    func testCloseAndPruneRemoveOnlyMatchingEntries() {
        let a = MiniAppID("alpha")
        let b = MiniAppID("beta")
        let c = MiniAppID("gamma")

        var sessions = MiniAppSwitcherSessions(ids: [a, b, a, c, MiniAppID("Bad ID")])
        XCTAssertEqual(sessions.ids, [a, b, c])

        sessions.close(b)
        XCTAssertEqual(sessions.ids, [a, c])

        sessions.prune(keeping: [c])
        XCTAssertEqual(sessions.ids, [c])
    }

    func testVisibleIDsRespectsEnabledAndFocusFilter() {
        let a = MiniAppID("alpha")
        let b = MiniAppID("beta")
        let c = MiniAppID("gamma")
        let sessions = MiniAppSwitcherSessions(ids: [a, b, c])

        let visible = sessions.visibleIDs(enabled: [a, c], isShown: { $0 != a })
        XCTAssertEqual(visible, [c])
    }
}
