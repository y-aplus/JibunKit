import Foundation
import XCTest
@testable import JibunKitCore

final class SharedStorageDiagnosisTests: XCTestCase {
    private let group = "group.example.TEAM"
    private let info: [String: Any] = ["JibunKitAppGroup": "group.example", "ALTAppGroups": ["group.example.TEAM"]]

    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func plist(_ value: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
    }

    private func bytes(_ value: UInt32, bigEndian: Bool) -> Data {
        let little = (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * UInt32($0))) }
        return Data(bigEndian ? little.reversed() : little)
    }

    /// A Mach-O header, one unrelated command, the signature command and a
    /// signature with one unrelated blob before the entitlements.
    private func executable(groups: [String]?) throws -> Data {
        func little(_ values: UInt32...) -> Data { values.reduce(Data()) { $0 + bytes($1, bigEndian: false) } }
        func big(_ values: UInt32...) -> Data { values.reduce(Data()) { $0 + bytes($1, bigEndian: true) } }
        let signatureOffset: UInt32 = 32 + 8 + 16
        let header = little(0xFEED_FACF, 0, 0, 0, 2, 24, 0, 0) + little(0x1B, 8) + little(0x1D, 16, signatureOffset, 0)
        let other = big(0xFADE_0C02, 8)
        guard let groups else {
            return header + big(0xFADE_0CC0, 28, 1, 0, 20) + other
        }
        let xml = try plist(["com.apple.security.application-groups": groups])
        let blob = big(0xFADE_7171, UInt32(xml.count + 8)) + xml
        return header + big(0xFADE_0CC0, UInt32(36 + blob.count), 2, 0, 28, 5, 36) + other + blob
    }

    private func writeBundle(at url: URL, signed: [String]?, profile: [String]?) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try plist(["CFBundleExecutable": "Main"]).write(to: url.appendingPathComponent("Info.plist"))
        try executable(groups: signed).write(to: url.appendingPathComponent("Main"))
        if let profile {
            let xml = try plist(["Entitlements": ["com.apple.security.application-groups": profile]])
            try (Data([0x30, 0x82, 0xFF, 0x00]) + xml + Data([0x00, 0xA0])).write(
                to: url.appendingPathComponent("embedded.mobileprovision"))
        }
    }

    func testReportsWhichBundleLostTheGroup() throws {
        let folder = try temporaryFolder()
        let app = folder.appendingPathComponent("App.app")
        try writeBundle(at: app, signed: [], profile: [group])
        try writeBundle(at: app.appendingPathComponent("PlugIns/Widget.appex"), signed: [group], profile: nil)
        try writeBundle(at: app.appendingPathComponent("PlugIns/Share.appex"), signed: nil, profile: [])
        let preferences = folder.appendingPathComponent("home/Library/Preferences")
        try FileManager.default.createDirectory(at: preferences, withIntermediateDirectories: true)
        try Data(count: 12).write(to: preferences.appendingPathComponent("\(group).plist"))

        let diagnosis = SharedStorageDiagnosis.make(
            bundleURL: app, infoDictionary: info, homeURL: folder.appendingPathComponent("home")) { _ in nil }

        XCTAssertEqual(diagnosis.group, group)
        XCTAssertFalse(diagnosis.isAvailable)
        XCTAssertEqual(diagnosis.recordedGroups, [group])
        XCTAssertEqual(diagnosis.bundles, [
            .init(name: "App.app", signedGroups: [], profileGroups: [group]),
            .init(name: "Share.appex", signedGroups: [], profileGroups: []),
            .init(name: "Widget.appex", signedGroups: [group], profileGroups: nil),
        ])
        XCTAssertEqual(diagnosis.ownSettingsBytes, 12)
        XCTAssertNil(diagnosis.sharedSettingsBytes)
        XCTAssertTrue(diagnosis.report.contains("App.app signature: none"))
        XCTAssertTrue(diagnosis.report.contains("Widget.appex profile: unreadable"))
    }

    func testAvailableFolderReportsItsSettings() throws {
        let folder = try temporaryFolder()
        let shared = folder.appendingPathComponent("shared")
        let preferences = shared.appendingPathComponent("Library/Preferences")
        try FileManager.default.createDirectory(at: preferences, withIntermediateDirectories: true)
        try Data(count: 5).write(to: preferences.appendingPathComponent("\(group).plist"))
        let diagnosis = SharedStorageDiagnosis.make(
            bundleURL: folder.appendingPathComponent("Missing.app"), infoDictionary: info,
            homeURL: folder.appendingPathComponent("home")) { _ in shared }
        XCTAssertTrue(diagnosis.isAvailable)
        XCTAssertEqual(diagnosis.sharedSettingsBytes, 5)
        XCTAssertNil(diagnosis.ownSettingsBytes)
        XCTAssertEqual(diagnosis.bundles, [.init(name: "Missing.app", signedGroups: nil, profileGroups: nil)])
    }

    func testUnresolvedGroupIsNotLookedUp() throws {
        let diagnosis = SharedStorageDiagnosis.make(
            bundleURL: try temporaryFolder(), infoDictionary: ["JibunKitAppGroup": "group.example", "ALTAppGroups": ["group.other"]],
            homeURL: try temporaryFolder()) { _ in
            XCTFail("An unresolved group must not be opened")
            return nil
        }
        XCTAssertNil(diagnosis.group)
        XCTAssertFalse(diagnosis.isAvailable)
        XCTAssertEqual(diagnosis.recordedGroups, ["group.other"])
    }

    func testDamagedExecutablesAreUnreadable() throws {
        let whole = try executable(groups: [group])
        XCTAssertNotNil(SharedStorageDiagnosis.entitlements(inExecutable: whole))
        for length in 0..<whole.count {
            XCTAssertNil(SharedStorageDiagnosis.entitlements(inExecutable: whole.prefix(length)))
        }
        XCTAssertNil(SharedStorageDiagnosis.entitlements(inProfile: Data("no property list".utf8)))
    }
}
