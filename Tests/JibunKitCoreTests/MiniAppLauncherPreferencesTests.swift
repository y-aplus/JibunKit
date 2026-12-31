import Foundation
import XCTest
@testable import JibunKitCore

final class MiniAppLauncherPreferencesTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "jibunkit.tests.launcher.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testDefaultsLayoutAndSortOrder() {
        let prefs = MiniAppLauncherPreferences(defaults: makeDefaults())
        XCTAssertEqual(prefs.layout, .list)
        XCTAssertEqual(prefs.sortOrder, .custom)
        XCTAssertEqual(prefs.backButtonAction, .homeOnTap)
        XCTAssertEqual(prefs.pinnedIDs, [])
        XCTAssertEqual(prefs.customOrderIDs, [])

        prefs.layout = .grid
        prefs.sortOrder = .recent
        prefs.backButtonAction = .switcherOnTap
        XCTAssertEqual(prefs.layout, .grid)
        XCTAssertEqual(prefs.sortOrder, .recent)
        XCTAssertEqual(prefs.backButtonAction, .switcherOnTap)
    }

    func testPinningCustomOrderRecentAndAlphabeticalOrdering() {
        let prefs = MiniAppLauncherPreferences(defaults: makeDefaults())
        let a = MiniAppID("alpha")
        let b = MiniAppID("beta")
        let c = MiniAppID("gamma")
        let titles: [MiniAppID: String] = [a: "Zebra", b: "Apple", c: "Mango"]

        prefs.togglePin(b)
        XCTAssertTrue(prefs.isPinned(b))
        prefs.saveCustomOrder([c, a])

        let custom = prefs.ordered(ids: [a, b, c], recent: [a], titles: titles)
        XCTAssertEqual(custom.pinned, [b])
        XCTAssertEqual(custom.others, [c, a])

        prefs.sortOrder = .recent
        let recent = prefs.ordered(ids: [a, b, c], recent: [a, b], titles: titles)
        XCTAssertEqual(recent.pinned, [b])
        XCTAssertEqual(recent.others, [a, c])

        prefs.sortOrder = .alphabetical
        let alpha = prefs.ordered(ids: [a, b, c], recent: [], titles: titles)
        XCTAssertEqual(alpha.pinned, [b])
        XCTAssertEqual(alpha.others, [c, a])

        prefs.togglePin(b)
        XCTAssertFalse(prefs.isPinned(b))
    }

    func testCustomOrderPreservesHiddenFocusEntries() {
        let prefs = MiniAppLauncherPreferences(defaults: makeDefaults())
        let a = MiniAppID("alpha")
        let b = MiniAppID("beta")
        let hidden = MiniAppID("hidden")
        prefs.customOrderIDs = [a, hidden, b]
        prefs.saveCustomOrder([b, a])
        XCTAssertEqual(prefs.customOrderIDs, [b, a, hidden])
    }

    func testLauncherCatalogRoundTripsAndDropsInvalidIDs() {
        let defaults = makeDefaults()
        let entries = [
            MiniAppLauncherEntry(id: "counter", title: "Counter", systemImage: "plus.circle", tintColorName: "blue"),
            MiniAppLauncherEntry(id: "Invalid ID", title: "Bad", systemImage: "xmark"),
            MiniAppLauncherEntry(id: "builder", title: "Build", systemImage: "hammer"),
        ]
        MiniAppLauncherCatalog.save(entries, defaults: defaults)
        let loaded = MiniAppLauncherCatalog.load(defaults: defaults)
        XCTAssertEqual(loaded.map(\.id), ["counter", "builder"])
        XCTAssertEqual(loaded.first?.tintColorName, "blue")
    }

    func testLauncherCatalogKeepsIconAndReadsEntriesSavedWithoutOne() {
        let defaults = makeDefaults()
        let icon = Data([0x89, 0x50, 0x4E, 0x47])
        MiniAppLauncherCatalog.save(
            [MiniAppLauncherEntry(id: "notes", title: "Notes", systemImage: "note.text", iconPNG: icon)],
            defaults: defaults)
        XCTAssertEqual(MiniAppLauncherCatalog.load(defaults: defaults).first?.iconPNG, icon)

        defaults.set(Data(#"[{"id":"notes","title":"Notes","systemImage":"note.text"}]"#.utf8),
                     forKey: MiniAppLauncherCatalog.storageKey)
        let old = MiniAppLauncherCatalog.load(defaults: defaults)
        XCTAssertEqual(old.map(\.id), ["notes"])
        XCTAssertNil(old.first?.iconPNG)
    }

    func testTintPaletteIsDeterministicAndHonorsExplicitChoice() {
        let id = MiniAppID("notes")
        XCTAssertEqual(MiniAppTintPalette.resolvedName(explicit: "orange", for: id), "orange")
        let fallback1 = MiniAppTintPalette.resolvedName(explicit: nil, for: id)
        let fallback2 = MiniAppTintPalette.resolvedName(explicit: "unknown", for: id)
        XCTAssertEqual(fallback1, fallback2)
        XCTAssertTrue(MiniAppTintPalette.names.contains(fallback1))
    }
}
