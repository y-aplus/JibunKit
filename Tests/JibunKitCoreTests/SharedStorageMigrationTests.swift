import Foundation
import XCTest
@testable import JibunKitCore

final class SharedStorageMigrationTests: XCTestCase {
    private struct Setup {
        let home: URL
        let container: URL
        let suite: String
        let defaults: UserDefaults
        var migration: SharedStorageMigration {
            .init(homeURL: home, containerURL: container, logicalGroup: "group.example", signedGroup: suite)
        }
    }

    private func makeSetup() throws -> Setup {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "group.example.\(UUID().uuidString)"
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        return Setup(home: root.appendingPathComponent("home"), container: root.appendingPathComponent("shared"),
                     suite: suite, defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    private func write(_ text: String, to path: String, in folder: URL) throws {
        let url = folder.appendingPathComponent("Library/Application Support/JibunKit/" + path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ path: String, in folder: URL) -> String? {
        let url = folder.appendingPathComponent("Library/Application Support/JibunKit/" + path)
        return (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
    }

    private func writeSettings(_ values: [String: Any], group: String, in folder: URL) throws {
        let url = folder.appendingPathComponent("Library/Preferences/\(group).plist")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0).write(to: url)
    }

    private func backups(_ setup: Setup) throws -> [String] {
        let url = setup.home.appendingPathComponent("Library/Application Support/JibunKit/SharedStorageMigration")
        return try FileManager.default.contentsOfDirectory(atPath: url.path).filter { $0.hasPrefix("backup-") }.sorted()
    }

    func testDataInUseReplacesOldSharedDataAndBothCopiesRemain() throws {
        let setup = try makeSetup()
        let current: [String: Any] = ["count": 7, "state": Data([1, 2]), "list": ["a", "b"]]
        try writeSettings(current, group: "group.example", in: setup.home)
        try writeSettings(["count": 1, "gone": true], group: setup.suite, in: setup.container)
        setup.defaults.set(1, forKey: "count")
        setup.defaults.set(true, forKey: "gone")
        try write("current", to: "SharedState/alarm.json", in: setup.home)
        try write("lock", to: "SharedState/alarm.lock", in: setup.home)
        try write("old", to: "SharedState/alarm.json", in: setup.container)
        try write("db", to: "Features/notes/db", in: setup.home)
        try write("old db", to: "Features/notes/db", in: setup.container)
        try write("old wal", to: "Features/notes/db-wal", in: setup.container)
        try write("only shared", to: "Features/records/db", in: setup.container)
        try write("crash", to: "CrashReports/a.json", in: setup.home)

        XCTAssertEqual(try setup.migration.run(settings: setup.defaults), .done)

        XCTAssertEqual(setup.defaults.integer(forKey: "count"), 7)
        XCTAssertEqual(setup.defaults.data(forKey: "state"), Data([1, 2]))
        XCTAssertEqual(setup.defaults.stringArray(forKey: "list"), ["a", "b"])
        XCTAssertNil(setup.defaults.object(forKey: "gone"))
        XCTAssertEqual(read("SharedState/alarm.json", in: setup.container), "current")
        XCTAssertNil(read("SharedState/alarm.lock", in: setup.container))
        XCTAssertEqual(read("Features/notes/db", in: setup.container), "db")
        XCTAssertNil(read("Features/notes/db-wal", in: setup.container))
        XCTAssertEqual(read("Features/records/db", in: setup.container), "only shared")
        XCTAssertNil(read("CrashReports/a.json", in: setup.container))

        let backup = try XCTUnwrap(backups(setup).first)
        XCTAssertEqual(read("SharedStorageMigration/\(backup)/SharedState/alarm.json", in: setup.home), "old")
        XCTAssertEqual(read("SharedStorageMigration/\(backup)/Features/notes/db-wal", in: setup.home), "old wal")
        XCTAssertNotNil(read("SharedStorageMigration/\(backup)/settings.plist", in: setup.home))
        XCTAssertEqual(read("SharedState/alarm.json", in: setup.home), "current")
    }

    func testLaterLaunchesLeaveNewSharedDataAlone() throws {
        let setup = try makeSetup()
        try writeSettings(["count": 7], group: "group.example", in: setup.home)
        XCTAssertEqual(try setup.migration.run(settings: setup.defaults), .done)
        setup.defaults.set(8, forKey: "count")
        XCTAssertEqual(try setup.migration.run(settings: setup.defaults), .alreadyDone)
        XCTAssertEqual(setup.defaults.integer(forKey: "count"), 8)

        // An earlier build was installed again and changed its own copy.
        try writeSettings(["count": 9, "new": "x"], group: "group.example", in: setup.home)
        XCTAssertEqual(try setup.migration.run(settings: setup.defaults), .done)
        XCTAssertEqual(setup.defaults.integer(forKey: "count"), 9)
    }

    func testNothingInTheAppFolderChangesNothing() throws {
        let setup = try makeSetup()
        setup.defaults.set(3, forKey: "count")
        XCTAssertEqual(try setup.migration.run(settings: setup.defaults), .notNeeded)
        XCTAssertEqual(setup.defaults.integer(forKey: "count"), 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: setup.home.path))
    }

    func testUnreadableSettingsFailAndTheFirstBackupSurvivesARetry() throws {
        let setup = try makeSetup()
        let settings = setup.home.appendingPathComponent("Library/Preferences/group.example.plist")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("damaged".utf8).write(to: settings)
        try write("current", to: "SharedState/alarm.json", in: setup.home)
        try write("old", to: "SharedState/alarm.json", in: setup.container)

        for _ in 0..<2 {
            XCTAssertThrowsError(try setup.migration.run(settings: setup.defaults)) {
                XCTAssertEqual($0 as? SharedStorageMigration.Failure, .unreadableSettings)
            }
        }
        try writeSettings(["count": 7], group: "group.example", in: setup.home)
        XCTAssertEqual(try setup.migration.run(settings: setup.defaults), .done)
        let names = try backups(setup)
        XCTAssertEqual(names.count, 1)
        XCTAssertEqual(read("SharedStorageMigration/\(names[0])/SharedState/alarm.json", in: setup.home), "old")
    }

    func testMatchesOnlyOneRenamedGroup() {
        XCTAssertEqual(SignedSharedGroup.match("group.a", in: ["group.b.T", "group.a.T"]), "group.a.T")
        XCTAssertNil(SignedSharedGroup.match("group.a", in: ["group.a", "group.a.T"]))
        XCTAssertNil(SignedSharedGroup.match("group.a", in: ["group.a.T", "group.a.U"]))
        XCTAssertNil(SignedSharedGroup.match("group.a", in: ["group.ab.T"]))
        XCTAssertNil(SignedSharedGroup.match("group.a", in: []))
    }
}
