import XCTest
@testable import JibunKitCore

@MainActor
final class MiniAppLockTests: XCTestCase {
    @MainActor
    private final class Prompt {
        var asked: [MiniAppID] = []
        private var waiting: [CheckedContinuation<MiniAppLockResult, Never>] = []

        func authenticate(_ id: MiniAppID) async -> MiniAppLockResult {
            asked.append(id)
            return await withCheckedContinuation { waiting.append($0) }
        }

        func answer(_ result: MiniAppLockResult) async {
            await settle()
            waiting.removeFirst().resume(returning: result)
            await settle()
        }
    }

    private let notes = MiniAppID("notes")
    private let counter = MiniAppID("counter")

    private func makeStore(suite: String = "lock-tests-\(UUID().uuidString)") -> MiniAppLockStore {
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return MiniAppLockStore(defaults: UserDefaults(suiteName: suite)!)
    }

    private func makeSession(locked: MiniAppID...) -> (MiniAppLockSession, MiniAppLockStore, Prompt) {
        let store = makeStore()
        for id in locked { store.setLocked(true, for: id) }
        let prompt = Prompt()
        return (MiniAppLockSession(store: store) { await prompt.authenticate($0) }, store, prompt)
    }

    func testChoiceSurvivesRelaunch() {
        let suite = "lock-tests-\(UUID().uuidString)"
        let store = makeStore(suite: suite)
        store.setLocked(true, for: notes)
        store.setLocked(true, for: counter)
        store.setLocked(false, for: counter)
        XCTAssertEqual(makeStore(suite: suite).lockedIDs, [notes])
    }

    func testUnlockedMiniAppIsNeverCoveredOrAskedFor() async {
        let (session, _, prompt) = makeSession(locked: notes)
        session.didBecomeActive()
        session.select(counter)
        session.willResignActive()
        XCTAssertTrue(session.showsContent)
        XCTAssertEqual(session.cover, .none)
        await settle()
        XCTAssertEqual(prompt.asked, [])
    }

    func testColdLaunchWaitsForTheWindowThenAsksOnce() async {
        let (session, _, prompt) = makeSession(locked: notes)
        session.select(notes)
        await settle()
        XCTAssertEqual(prompt.asked, [])
        XCTAssertFalse(session.showsContent)

        session.didBecomeActive()
        // The system prompt itself takes the window out of front and back.
        session.willResignActive()
        session.didBecomeActive()
        XCTAssertTrue(session.isAuthenticating)
        await prompt.answer(.success)
        XCTAssertEqual(prompt.asked, [notes])
        XCTAssertTrue(session.showsContent)
        XCTAssertEqual(session.cover, .none)
    }

    func testCancelAndFailureStayLockedUntilTheOwnerTriesAgain() async {
        let (session, _, prompt) = makeSession(locked: notes)
        session.didBecomeActive()
        session.select(notes)
        session.willResignActive()
        await prompt.answer(.cancelled)
        session.didBecomeActive()
        await settle()
        XCTAssertEqual(prompt.asked.count, 1)
        XCTAssertFalse(session.showsContent)
        XCTAssertNil(session.failure)

        session.unlock()
        session.unlock()
        await prompt.answer(.passcodeNotSet)
        XCTAssertEqual(prompt.asked.count, 2)
        XCTAssertEqual(session.failure, .passcodeNotSet)
        XCTAssertFalse(session.showsContent)

        session.unlock()
        XCTAssertNil(session.failure)
        await prompt.answer(.success)
        XCTAssertTrue(session.showsContent)
    }

    func testCoverKeepsTheScreenAndBackgroundLocksAgain() async {
        let (session, _, prompt) = makeSession(locked: notes)
        var covers: [MiniAppLockSession.Cover] = []
        session.onChange = { [unowned session] in covers.append(session.cover) }
        session.didBecomeActive()
        session.select(notes)
        await prompt.answer(.success)

        covers = []
        session.willResignActive()
        XCTAssertEqual(covers, [.privacy])
        session.didBecomeActive()
        XCTAssertEqual(session.cover, .none)
        XCTAssertEqual(prompt.asked.count, 1)

        session.willResignActive()
        session.didEnterBackground()
        XCTAssertEqual(session.cover, .locked)
        XCTAssertTrue(session.showsContent)
        await settle()
        XCTAssertEqual(prompt.asked.count, 1)

        session.didBecomeActive()
        XCTAssertEqual(session.cover, .locked)
        await prompt.answer(.success)
        XCTAssertEqual(session.cover, .none)
    }

    func testLeavingTheMiniAppLocksItAgain() async {
        let (session, _, prompt) = makeSession(locked: notes)
        session.didBecomeActive()
        session.select(notes)
        await prompt.answer(.success)
        session.select(notes)
        XCTAssertTrue(session.showsContent)

        for other in [nil, counter] {
            session.select(other)
            XCTAssertEqual(session.cover, .none)
            session.select(notes)
            XCTAssertFalse(session.showsContent)
            await prompt.answer(.success)
            XCTAssertTrue(session.showsContent)
        }
        XCTAssertEqual(prompt.asked.count, 3)
    }

    func testLateSuccessDoesNotOpenWhatWasLeft() async {
        let (session, _, prompt) = makeSession(locked: notes, counter)
        session.didBecomeActive()
        session.select(notes)
        await settle()
        session.select(counter)
        await settle()
        await prompt.answer(.success) // for notes
        XCTAssertFalse(session.showsContent)
        await prompt.answer(.success) // for counter
        XCTAssertTrue(session.showsContent)
        XCTAssertEqual(prompt.asked, [notes, counter])

        session.select(notes)
        await settle()
        session.didEnterBackground()
        await prompt.answer(.success)
        XCTAssertFalse(session.showsContent)
    }

    func testLockingFromAnotherWindowHidesAnOpenScreen() {
        let (session, store, _) = makeSession()
        session.didBecomeActive()
        session.select(notes)
        XCTAssertTrue(session.showsContent)
        store.setLocked(true, for: notes)
        XCTAssertFalse(session.showsContent)
    }
}

/// Lets the session's own task run up to its next wait.
@MainActor
private func settle() async { for _ in 0..<20 { await Task.yield() } }
