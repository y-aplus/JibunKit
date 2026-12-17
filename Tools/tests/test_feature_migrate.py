import contextlib
import importlib.util
import io
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


def load_tool(name, path):
    spec = importlib.util.spec_from_file_location(name, ROOT / path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


MODULE = load_tool('jibunkit_feature_migrate', 'Tools/jibunkit-feature.py')
PACKAGE_TESTS = load_tool('test_module_packages_tool', 'Tools/test-module-packages.py')


def git(cwd, *arguments):
    result = subprocess.run(['git', '-c', 'user.name=Test', '-c', 'user.email=test@example.com',
                             '-c', 'core.autocrlf=false', *arguments], cwd=cwd, capture_output=True, check=True)
    return result.stdout.decode().strip()


def write(base, name, data):
    path = base / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data if isinstance(data, bytes) else data.encode('utf-8'))


class MaskTests(unittest.TestCase):
    def testBlanksCommentsAndStringContentsAtTheSamePositions(self):
        text = 'let a = "x(y" // Image("c")\n/* f( /* nested */ ) */ let b = #"r"q"# + """\nm)\n"""\nlet c = "\\(f("i"))"'
        masked = MODULE.mask_code(text)
        self.assertEqual(len(masked), len(text))
        self.assertEqual(masked.count('\n'), text.count('\n'))
        self.assertNotIn('(', masked.replace('\\(', ''))  # Only the interpolation's own parentheses remain masked.
        self.assertNotIn('Image', masked)
        self.assertIn('let b = #"___"#', masked)
        self.assertTrue(masked.startswith('let a = "___"'))


class BundleRewriteTests(unittest.TestCase):
    def rewrite(self, text, localized=True):
        return MODULE.add_module_bundles(text, localized)

    def testAddsTheFeatureBundleWhereTheArgumentBelongs(self):
        text = '\n'.join([
            'Image("logo")',
            'Image("logo", label: Text("L"))',
            'Image("logo", bundle: .main)',
            'Color("Accent")',
            'Text("hello")',
            'Text("hello", tableName: "T", comment: "c")',
            'Text(verbatim: "raw")',
            'Text(String(localized: "Hi \\(name)",',
            '            table: "T"))',
            'NSLocalizedString("bye", comment: "")',
            'NSLocalizedString("bye", tableName: "T", comment: "")',
            'String(localized: "k", defaultValue: "v")',
            'UIImage(named: "pic")',
            'UIImage(named: "pic", in: nil, with: nil)',
            'UIImage(named: "pic", compatibleWith: traits)',
            'UIColor(named: "Accent")',
            '// Image("comment")',
            'let s = "Image(\\"inside\\")"',
        ])
        result, changed, left = self.rewrite(text)
        self.assertEqual(result.split('\n'), [
            'Image("logo", bundle: .module)',
            'Image("logo", bundle: .module, label: Text("L", bundle: .module))',
            'Image("logo", bundle: .main)',
            'Color("Accent", bundle: .module)',
            'Text("hello", bundle: .module)',
            'Text("hello", tableName: "T", bundle: .module, comment: "c")',
            'Text(verbatim: "raw")',
            'Text(String(localized: "Hi \\(name)",',
            '            table: "T", bundle: .module))',
            'NSLocalizedString("bye", bundle: .module, comment: "")',
            'NSLocalizedString("bye", tableName: "T", bundle: .module, comment: "")',
            'String(localized: "k", defaultValue: "v", bundle: .module)',
            'UIImage(named: "pic", in: .module, with: nil)',
            'UIImage(named: "pic", in: nil, with: nil)',
            'UIImage(named: "pic", compatibleWith: traits)',
            'UIColor(named: "Accent", in: .module, compatibleWith: nil)',
            '// Image("comment")',
            'let s = "Image(\\"inside\\")"',
        ])
        self.assertIn(('asset-lookup', 15), left)
        self.assertIn(('localized-text', 5), changed)

    def testTextStaysWithoutLocalizableStrings(self):
        result, _, _ = self.rewrite('Text("hello")', localized=False)
        self.assertEqual(result, 'Text("hello")')


APP = '''import SwiftUI

@main
struct DemoApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = Store()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
        }
        .modelContainer(for: Item.self)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

struct Store {}
'''


class RootViewTests(unittest.TestCase):
    def testTheAppBecomesAPublicRootView(self):
        text, notes = MODULE.app_to_root_view(APP, 'DemoRootView', 'dark')
        self.assertIn('public struct DemoRootView: View {', text)
        self.assertIn('@StateObject private var store = Store()', text)
        self.assertIn('    public init() {}\n', text)
        self.assertIn('    public var body: some View {\n        Group {\n            ContentView()\n'
                      '                .environmentObject(store)\n        }\n        .modelContainer(for: Item.self)\n'
                      '        .environment(\\.colorScheme, .dark)\n    }\n}', text)
        self.assertNotIn('@main', text)
        self.assertNotIn('UIApplicationDelegateAdaptor', text)
        self.assertNotIn('.commands', text)
        self.assertIn('struct Store {}', text)
        self.assertEqual(len(notes), 2)
        self.assertIn('dropped the scene modifier .commands', notes[0] + notes[1])
        self.assertIn('`delegate`; move the app delegate', notes[0] + notes[1])

    def testAnExistingInitializerBecomesPublicAndAUsedDelegateIsNamed(self):
        app = APP.replace('    var body', '    init() { setUp() }\n\n    var body').replace(
            'ContentView()', 'delegate.rootView')
        text, notes = MODULE.app_to_root_view(app, 'DemoRootView')
        self.assertIn('    public init() { setUp() }', text)
        self.assertNotIn('public init() {}', text)
        self.assertTrue(any('still uses `delegate`' in note for note in notes))

    def testConditionalModifiersStayAsWritten(self):
        app = APP.replace('        .modelContainer(for: Item.self)\n',
                          '        #if os(macOS)\n        .windowStyle(.hiddenTitleBar)\n        #endif\n'
                          '        .modelContainer(for: Item.self)\n')
        text, _ = MODULE.app_to_root_view(app, 'DemoRootView')
        self.assertIn('        }\n        #if os(macOS)\n        .windowStyle(.hiddenTitleBar)\n        #endif\n'
                      '        .modelContainer(for: Item.self)\n    }', text)

    def testUnusualAppsAreLeftAlone(self):
        cases = {
            'struct DemoApp: App {}': 'no SwiftUI App',
            APP.replace('WindowGroup', 'DocumentGroup'): 'does not start with a WindowGroup',
            APP.replace('        .modelContainer', '        Settings { Text("s") }\n        .modelContainer'):
                'more than one scene',
        }
        for app, reason in cases.items():
            text, result = MODULE.app_to_root_view(app, 'DemoRootView')
            self.assertIsNone(text)
            self.assertIn(reason, result)


# An app in the Xcode 16 format: a folder the target mirrors, minus an exception.
PROJECT = r'''// !$*UTF8*$!
{
	objects = {
		ROOT = {isa = PBXProject; buildConfigurationList = PCL; developmentRegion = en; mainGroup = MAIN;
			packageReferences = (KIT, CORE, ); targets = (APP, ); };
		MAIN = {isa = PBXGroup; children = (FOLDER, ); sourceTree = "<group>"; };
		FOLDER = {isa = PBXFileSystemSynchronizedRootGroup; exceptions = (EXCEPT, ); path = Demo; sourceTree = "<group>"; };
		EXCEPT = {isa = PBXFileSystemSynchronizedBuildFileExceptionSet; membershipExceptions = (Info.plist, Unused, ); target = APP; };
		PCL = {isa = XCConfigurationList; buildConfigurations = (PRELEASE, ); };
		PRELEASE = {isa = XCBuildConfiguration; name = Release; buildSettings = {SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 18.0; }; };
		APP = {isa = PBXNativeTarget; name = Demo; productType = "com.apple.product-type.application";
			buildConfigurationList = ACL; fileSystemSynchronizedGroups = (FOLDER, );
			packageProductDependencies = (KITPRODUCT, COREPRODUCT, PLUGIN, ); };
		ACL = {isa = XCConfigurationList; buildConfigurations = (ARELEASE, ); };
		ARELEASE = {isa = XCBuildConfiguration; name = Release; buildSettings = {
			INFOPLIST_FILE = Demo/Info.plist;
			INFOPLIST_KEY_CFBundleDisplayName = "Demo Notes";
			INFOPLIST_KEY_NSCameraUsageDescription = "Scan notes";
			INFOPLIST_KEY_NSSupportsLiveActivities = YES;
			INFOPLIST_KEY_UILaunchScreen_Generation = YES;
			CODE_SIGN_ENTITLEMENTS = Demo/Demo.entitlements;
			SWIFT_VERSION = 5.0;
		}; };
		KIT = {isa = XCRemoteSwiftPackageReference; repositoryURL = "https://github.com/example/Kit.git";
			requirement = {kind = upToNextMinorVersion; minimumVersion = 1.2.0; }; };
		CORE = {isa = XCLocalSwiftPackageReference; relativePath = Packages/Core; };
		KITPRODUCT = {isa = XCSwiftPackageProductDependency; package = KIT; productName = Kit; };
		COREPRODUCT = {isa = XCSwiftPackageProductDependency; package = CORE; productName = Core; };
		PLUGIN = {isa = XCSwiftPackageProductDependency; package = KIT; productName = "plugin:Lint"; };
	};
	rootObject = ROOT;
}
'''

VIEW = '''import SwiftUI

struct ContentView: View {
    var body: some View {
        VStack {
            Image("logo")
            Text("hello")
            Button("Open") { UIApplication.shared.open(url) }
        }
        .onAppear { UserDefaults.standard.set(1, forKey: "k") }
    }
}
'''


class MigrateTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        base = Path(self.temporary.name)
        self.root = base / 'host'
        shutil.copytree(ROOT / 'Tuist/Templates', self.root / 'Tuist/Templates')
        git(self.root, 'init', '-q')
        self.upstream = base / 'app'
        up = self.upstream
        write(up, 'Demo.xcodeproj/project.pbxproj', PROJECT)
        write(up, 'Demo/DemoApp.swift', APP)
        write(up, 'Demo/Views/ContentView.swift', VIEW)
        write(up, 'Demo/Unused/Old.swift', 'struct Old {}\n')
        write(up, 'Demo/Legacy.m', '#import <Foundation/Foundation.h>\n')
        write(up, 'Demo/Info.plist', plistlib.dumps({
            'CFBundleIdentifier': '$(PRODUCT_BUNDLE_IDENTIFIER)', 'UIBackgroundModes': ['audio'],
            'UIAppFonts': ['Demo.ttf'], 'UIUserInterfaceStyle': 'Dark', 'LastUpdate': plistlib.dumps({})[:0] or b'x'}))
        write(up, 'Demo/Demo.entitlements', plistlib.dumps({
            'aps-environment': 'development', 'com.apple.security.application-groups': ['group.demo'],
            'com.apple.developer.healthkit': True}))
        write(up, 'Demo/Assets.xcassets/Contents.json', '{}')
        write(up, 'Demo/Assets.xcassets/logo.imageset/Contents.json', '{}')
        write(up, 'Demo/en.lproj/Localizable.strings', '"hello" = "Hello";\n')
        write(up, 'Demo/ja.lproj/InfoPlist.strings', '/* camera */\n"NSCameraUsageDescription" = "メモを読み取ります";\n'
                                                    'CFBundleDisplayName = "デモ";\n')
        write(up, 'Demo/Sounds/ding.caf', b'\x00\x01')
        write(up, 'Demo/big.png', b'version https://git-lfs.github.com/spec/v1\noid sha256:00\nsize 9\n')
        write(up, '.gitattributes', '*.png filter=lfs diff=lfs merge=lfs -text\n')
        write(up, 'Packages/Core/Package.swift', 'let package = Package(name: "Core")\n')
        write(up, 'Packages/Core/Sources/Core/Core.swift', 'public struct Core {}\n')
        write(up, 'DemoTests/DemoTests.swift', 'import XCTest\n')
        git(up, 'init', '-q')
        git(up, 'add', '-A')
        git(up, 'commit', '-q', '-m', 'app')
        self.commit = git(up, 'rev-parse', 'HEAD')

    def tearDown(self):
        self.temporary.cleanup()

    def run_main(self, *arguments):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            status = MODULE.main(['--root', str(self.root), *arguments])
        return status, out.getvalue(), err.getvalue()

    def migrate(self):
        status, out, err = self.run_main('migrate', str(self.upstream), '--name', 'Notes')
        self.assertEqual(status, 0, err)
        return self.root / 'Modules/Notes', out

    def testWritesADraftFeatureWithTheMechanicalChanges(self):
        module, out = self.migrate()
        source = module / 'Sources/NotesFeature'
        files = sorted(p.relative_to(source).as_posix() for p in source.rglob('*') if p.is_file())
        self.assertEqual(files, ['Assets.xcassets/Contents.json', 'Assets.xcassets/logo.imageset/Contents.json',
                                 'DemoApp.swift', 'Sounds/ding.caf', 'Views/ContentView.swift',
                                 'en.lproj/Localizable.strings'])
        self.assertFalse((source / 'NotesRootView.swift').exists())
        app = (source / 'DemoApp.swift').read_text(encoding='utf-8')
        self.assertIn('public struct NotesRootView: View {', app)
        self.assertIn('.environment(\\.colorScheme, .dark)', app)
        view = (source / 'Views/ContentView.swift').read_text(encoding='utf-8')
        self.assertIn('Image("logo", bundle: .module)', view)
        self.assertIn('Text("hello", bundle: .module)', view)
        self.assertEqual((module / 'Packages/Core/Sources/Core/Core.swift').read_text(encoding='utf-8'),
                         'public struct Core {}\n')
        package = (module / 'Package.swift').read_text(encoding='utf-8')
        for line in ('defaultLocalization: "en",',
                     '.package(url: "https://github.com/example/Kit.git", .upToNextMinor(from: "1.2.0")),',
                     '.package(path: "Packages/Core"),',
                     '.product(name: "Kit", package: "Kit"),', '.product(name: "Core", package: "Core"),',
                     '.process("Assets.xcassets"),', '.process("Sounds/ding.caf"),', '.process("en.lproj"),',
                     'swiftSettings: [.swiftLanguageMode(.v5)]'):
            self.assertIn(line, package)
        manifest = json.loads((module / 'JibunKitFeature.json').read_text(encoding='utf-8'))
        self.assertEqual(manifest, {
            'schema': 1, 'id': 'notes', 'draft': True, 'products': ['NotesFeature'], 'sources': ['Integration/**'],
            'definitions': ['NotesMiniApp.definition'],
            'app': {'infoPlist': {'NSCameraUsageDescription': 'Scan notes', 'NSSupportsLiveActivities': True,
                                  'UIBackgroundModes': ['audio']},
                    'entitlements': {'com.apple.developer.healthkit': True},
                    'localizedInfoPlist': {'ja': {'NSCameraUsageDescription': 'メモを読み取ります'}}}})
        integration = (module / 'Integration/NotesMiniApp.swift').read_text(encoding='utf-8')
        self.assertIn('MiniAppID("notes")', integration)
        self.assertIn('title: "Demo Notes"', integration)
        report = (module / 'MIGRATION.md').read_text(encoding='utf-8')
        self.assertEqual(out.split('\n\nWrote Modules/Notes')[0] + '\n', report)
        self.assertIn(f'at {self.commit} (HEAD), Xcode project Demo.xcodeproj, target Demo.', report)
        self.assertIn('## Changed', report)
        self.assertIn('## Still to change', report)
        for expected in ('[standard-defaults]', '[open-url]', 'Sources/NotesFeature/Views/ContentView.swift:10',
                         'aps-environment', 'Legacy.m', 'plugin', 'UIAppFonts', 'LastUpdate',
                         'App Groups (group.demo)', '## Not brought from the app',
                         'stored with Git LFS', 'Demo/big.png'):
            self.assertIn(expected, report)

    def testADraftStaysOutOfSyncCheckAndPackageTestsUntilConnected(self):
        module, _ = self.migrate()
        self.assertTrue(MODULE.is_draft(module))
        self.assertTrue(PACKAGE_TESTS.is_draft(module))
        MODULE.sync(self.root)
        self.assertNotIn('Modules/Notes', (self.root / MODULE.HELPER).read_text(encoding='utf-8'))
        status, out, _ = self.run_main('check')
        self.assertEqual(status, 0)
        self.assertIn('0 finding(s) in 0 location(s)', out)
        status, out, _ = self.run_main('sync')
        self.assertIn('Draft, not connected: Modules/Notes', out)

        before = (module / 'JibunKitFeature.json').read_bytes()
        status, _, err = self.run_main('connect', 'Notes')
        self.assertEqual(status, 1)
        self.assertIn('[standard-defaults]', err)
        self.assertEqual((module / 'JibunKitFeature.json').read_bytes(), before)

        status, out, err = self.run_main('connect', 'Notes', '--ignore-check')
        self.assertEqual(status, 0, err)
        self.assertNotIn('draft', json.loads((module / 'JibunKitFeature.json').read_text(encoding='utf-8')))
        self.assertIn('path: "Modules/Notes"', (self.root / MODULE.HELPER).read_text(encoding='utf-8'))
        status, _, err = self.run_main('connect', 'Notes')
        self.assertIn('not a draft', err)

    def testRemoveDeletesADraftButNotAFeatureMadeByHand(self):
        module, _ = self.migrate()
        status, out, err = self.run_main('remove', 'Notes')
        self.assertEqual(status, 0, err)
        self.assertFalse(module.exists())
        MODULE.new(self.root, 'Own', run_sync=False)
        status, _, err = self.run_main('remove', 'Own')
        self.assertEqual(status, 1)
        self.assertIn('is not a draft', err)
        self.assertTrue((self.root / 'Modules/Own').exists())

    def testConnectsOnceCheckIsClean(self):
        module, _ = self.migrate()
        view = module / 'Sources/NotesFeature/Views/ContentView.swift'
        view.write_text(view.read_text(encoding='utf-8')
                        .replace('UIApplication.shared.open(url)', 'open()')
                        .replace('UserDefaults.standard.set(1, forKey: "k")', 'save()'), encoding='utf-8')
        status, out, err = self.run_main('connect', 'Notes')
        self.assertEqual(status, 0, err)
        self.assertIn('Connected Modules/Notes', out)

    def testRefusesExistingNamesAndUnknownApps(self):
        self.migrate()
        status, _, err = self.run_main('migrate', str(self.upstream), '--name', 'Notes')
        self.assertIn('already exists', err)
        status, _, err = self.run_main('migrate', str(self.upstream), '--name', 'Other', '--target', 'Nope')
        self.assertIn("No iOS app target 'Nope'; found: Demo", err)
        empty = Path(self.temporary.name) / 'empty'
        write(empty, 'README.md', 'x')
        git(empty, 'init', '-q')
        git(empty, 'add', '-A')
        git(empty, 'commit', '-q', '-m', 'x')
        status, _, err = self.run_main('migrate', str(empty), '--name', 'Empty')
        self.assertIn('found neither', err)
        self.assertFalse((self.root / 'Modules/Empty').exists())

    def testReportsCollisionsWithConnectedFeatures(self):
        MODULE.new(self.root, 'Notes', run_sync=False)
        status, out, err = self.run_main('migrate', str(self.upstream), '--name', 'Memo', '--id', 'notes')
        self.assertEqual(status, 0, err)
        self.assertIn("The Feature ID 'notes' is also used by Modules/Notes", out)

    def testFilesAddedByExceptionsAndPackagesFoundByProduct(self):
        # A folder the target does not include lists the files it does include;
        # a product without a package reference comes from a package in the repository.
        repository = Path(self.temporary.name) / 'listed'
        write(repository, 'Listed.xcodeproj/project.pbxproj', r'''{ objects = {
            R = {isa = PBXProject; buildConfigurationList = L; mainGroup = G; targets = (T); };
            G = {isa = PBXGroup; children = (APPF, VIEWS, ); sourceTree = "<group>"; };
            APPF = {isa = PBXFileSystemSynchronizedRootGroup; path = App; sourceTree = "<group>"; };
            VIEWS = {isa = PBXFileSystemSynchronizedRootGroup; exceptions = (E, ); path = Views; sourceTree = "<group>"; };
            E = {isa = PBXFileSystemSynchronizedBuildFileExceptionSet; membershipExceptions = (Used.swift, ); target = T; };
            L = {isa = XCConfigurationList; buildConfigurations = (C); };
            C = {isa = XCBuildConfiguration; name = Release; buildSettings = {SDKROOT = iphoneos; SWIFT_VERSION = 6.0; }; };
            T = {isa = PBXNativeTarget; name = Listed; productType = "com.apple.product-type.application";
                 buildConfigurationList = L; fileSystemSynchronizedGroups = (APPF, ); packageProductDependencies = (U, ); };
            U = {isa = XCSwiftPackageProductDependency; productName = Util; };
        }; rootObject = R; }''')
        write(repository, 'App/ListedApp.swift', APP.replace('DemoApp', 'ListedApp'))
        write(repository, 'Views/Used.swift', 'struct Used {}\n')
        write(repository, 'Views/Unused.swift', 'struct Unused {}\n')
        write(repository, 'Modules/Util/Package.swift', 'let package = Package(name: "Util", products: '
              '[.library(name: "Util", targets: ["Util"])], dependencies: [.package(path: "../Base")])\n')
        write(repository, 'Modules/Base/Package.swift', 'let package = Package(name: "Base")\n')
        git(repository, 'init', '-q')
        git(repository, 'add', '-A')
        git(repository, 'commit', '-q', '-m', 'x')
        status, _, err = self.run_main('migrate', str(repository), '--name', 'Listed')
        self.assertEqual(status, 0, err)
        module = self.root / 'Modules/Listed'
        source = module / 'Sources/ListedFeature'
        self.assertEqual(sorted(p.relative_to(source).as_posix() for p in source.rglob('*.swift')),
                         ['App/ListedApp.swift', 'Views/Used.swift'])
        package = (module / 'Package.swift').read_text(encoding='utf-8')
        self.assertIn('.package(path: "Packages/Util"),', package)
        self.assertIn('.product(name: "Util", package: "Util"),', package)
        self.assertTrue((module / 'Packages/Util/Package.swift').is_file())
        self.assertTrue((module / 'Packages/Base/Package.swift').is_file())

    def testClassicProjectsAndPlaygroundsApps(self):
        classic = Path(self.temporary.name) / 'classic'
        write(classic, 'Classic.xcodeproj/project.pbxproj', r'''{ objects = {
            R = {isa = PBXProject; buildConfigurationList = L; mainGroup = G; targets = (T); };
            G = {isa = PBXGroup; children = (SRC, ); sourceTree = "<group>"; };
            SRC = {isa = PBXGroup; children = (A, V, ); path = Classic; sourceTree = "<group>"; };
            A = {isa = PBXFileReference; path = ClassicApp.swift; sourceTree = "<group>"; };
            V = {isa = PBXVariantGroup; children = (VEN, ); name = Localizable.strings; sourceTree = "<group>"; };
            VEN = {isa = PBXFileReference; name = en; path = en.lproj/Localizable.strings; sourceTree = "<group>"; };
            L = {isa = XCConfigurationList; buildConfigurations = (C); };
            C = {isa = XCBuildConfiguration; name = Release; buildSettings = {SDKROOT = iphoneos; SWIFT_VERSION = 6.0; }; };
            T = {isa = PBXNativeTarget; name = Classic; productType = "com.apple.product-type.application";
                 buildConfigurationList = L; buildPhases = (S, RES); };
            S = {isa = PBXSourcesBuildPhase; files = (BA); };
            RES = {isa = PBXResourcesBuildPhase; files = (BV); };
            BA = {isa = PBXBuildFile; fileRef = A; };
            BV = {isa = PBXBuildFile; fileRef = V; };
        }; rootObject = R; }''')
        write(classic, 'Classic/ClassicApp.swift', APP.replace('DemoApp', 'ClassicApp'))
        write(classic, 'Classic/en.lproj/Localizable.strings', '"a" = "A";\n')
        write(classic, 'Classic/NotInTarget.swift', 'struct X {}\n')
        playgrounds = Path(self.temporary.name) / 'play'
        write(playgrounds, 'Play.swiftpm/Package.swift', '// swift-tools-version: 5.9\nimport PackageDescription\n'
              'let package = Package(name: "Play", products: [.iOSApplication(name: "Play", targets: ["AppModule"],\n'
              '    displayName: "Play Time", capabilities: [.camera(purposeString: "Take photos"), .futureThing(purposeString: "Do"), .outgoingNetwork()])],\n'
              '  dependencies: [.package(url: "https://github.com/example/Lib", from: "2.0.0")],\n'
              '  targets: [.executableTarget(name: "AppModule", dependencies: [.product(name: "Lib", package: "lib")], path: ".")])\n')
        write(playgrounds, 'Play.swiftpm/MyApp.swift', APP.replace('DemoApp', 'MyApp'))
        for repository in (classic, playgrounds):
            git(repository, 'init', '-q')
            git(repository, 'add', '-A')
            git(repository, 'commit', '-q', '-m', 'x')
        status, _, err = self.run_main('migrate', str(classic), '--name', 'Classic')
        self.assertEqual(status, 0, err)
        source = self.root / 'Modules/Classic/Sources/ClassicFeature'
        self.assertEqual(sorted(p.name for p in source.rglob('*') if p.is_file()), ['ClassicApp.swift', 'Localizable.strings'])
        self.assertNotIn('swiftLanguageMode', (self.root / 'Modules/Classic/Package.swift').read_text(encoding='utf-8'))
        status, _, err = self.run_main('migrate', str(playgrounds), '--path', 'Play.swiftpm', '--name', 'Play')
        self.assertEqual(status, 0, err)
        module = self.root / 'Modules/Play'
        package = (module / 'Package.swift').read_text(encoding='utf-8')
        self.assertIn('.package(url: "https://github.com/example/Lib", from: "2.0.0"),', package)
        self.assertIn('.product(name: "Lib", package: "lib"),', package)
        self.assertIn('swiftLanguageMode(.v5)', package)
        manifest = json.loads((module / 'JibunKitFeature.json').read_text(encoding='utf-8'))
        self.assertEqual(manifest['app'], {'infoPlist': {'NSCameraUsageDescription': 'Take photos'}})
        self.assertIn('title: "Play Time"', (module / 'Integration/PlayMiniApp.swift').read_text(encoding='utf-8'))
        self.assertIn(".futureThing", (module / 'MIGRATION.md').read_text(encoding='utf-8'))

    def testSwiftDataRootViewAndCustomConfigMigration(self):
        repo = Path(self.temporary.name) / 'swiftdata_app'
        write(repo, 'SDApp.xcodeproj/project.pbxproj', r'''{ objects = {
            R = {isa = PBXProject; buildConfigurationList = L; mainGroup = G; targets = (T); };
            G = {isa = PBXGroup; children = (F, ); sourceTree = "<group>"; };
            F = {isa = PBXFileSystemSynchronizedRootGroup; path = App; sourceTree = "<group>"; };
            L = {isa = XCConfigurationList; buildConfigurations = (C); };
            C = {isa = XCBuildConfiguration; name = Release; buildSettings = {SDKROOT = iphoneos; SWIFT_VERSION = 6.0; }; };
            T = {isa = PBXNativeTarget; name = SDApp; productType = "com.apple.product-type.application";
                 buildConfigurationList = L; fileSystemSynchronizedGroups = (F, ); };
        }; rootObject = R; }''')
        write(repo, 'App/SDApp.swift', '''import SwiftUI
import SwiftData

@Model
final class Item {
    var title: String
    init(title: String) { self.title = title }
}

@main
struct SDApp: App {
    init() { prepare() }

    var body: some Scene {
        WindowGroup {
            Text("Items")
        }
        .modelContainer(for: [Item.self])
    }
}
''')
        write(repo, 'App/CustomStore.swift', '''import SwiftData

func makeCustomConfig() -> ModelConfiguration {
    ModelConfiguration("Secondary")
}
''')
        git(repo, 'init', '-q')
        git(repo, 'add', '-A')
        git(repo, 'commit', '-q', '-m', 'swiftdata')
        status, _, err = self.run_main('migrate', str(repo), '--name', 'Journal')
        self.assertEqual(status, 0, err)
        module = self.root / 'Modules/Journal'
        app_swift = (module / 'Sources/JournalFeature/SDApp.swift').read_text(encoding='utf-8')
        self.assertIn('public init(storeDirectory: URL? = nil)', app_swift)
        self.assertIn('self.migratedModelContainer = Self.makeMigratedModelContainer(storeDirectory: storeDirectory)', app_swift)
        self.assertIn('prepare()', app_swift)
        self.assertIn('let schema = Schema([Item.self])', app_swift)
        self.assertIn('ModelConfiguration(schema: schema, url: directory.appendingPathComponent("Journal.store"))', app_swift)
        self.assertIn('ModelContainer(for: schema, configurations: [configuration])', app_swift)
        self.assertIn('// jibunkit: allow documents-directory', app_swift)
        self.assertNotIn('.modelContainer(for:', app_swift)
        integration = (module / 'Integration/JournalMiniApp.swift').read_text(encoding='utf-8')
        self.assertIn('MiniAppFiles.shared(context: MiniAppContext(id: id))', integration)
        self.assertIn('try files.prepareDirectory()', integration)
        self.assertIn('Group {', integration)
        self.assertIn('JournalRootView(storeDirectory: directory)', integration)
        report = (module / 'MIGRATION.md').read_text(encoding='utf-8')
        self.assertIn('rewrote `.modelContainer(for:)`', report)
        self.assertIn('Custom SwiftData container/configuration setups', report)
        self.assertIn('let config = ModelConfiguration(url: storeURL)', report)
        # Standalone fallback is allowed; check passes cleanly and draft can connect.
        status, _, err = self.run_main('connect', 'Journal')
        self.assertEqual(status, 0, err)

    def testCoreDataPreservesModelBundlesAndWiresPersistentStore(self):
        repo = Path(self.temporary.name) / 'coredata_app'
        write(repo, 'CDApp.xcodeproj/project.pbxproj', r'''{ objects = {
            R = {isa = PBXProject; buildConfigurationList = L; mainGroup = G; targets = (T); };
            G = {isa = PBXGroup; children = (SRC, ); sourceTree = "<group>"; };
            SRC = {isa = PBXGroup; children = (A, P, M, D, MOM, MAP, ); path = CDApp; sourceTree = "<group>"; };
            A = {isa = PBXFileReference; path = CDApp.swift; sourceTree = "<group>"; };
            P = {isa = PBXFileReference; path = Persistence.swift; sourceTree = "<group>"; };
            M = {isa = PBXFileReference; path = CustomPersistence.swift; sourceTree = "<group>"; };
            D = {isa = XCVersionGroup; path = Notes.xcdatamodeld; children = (DV, ); sourceTree = "<group>"; };
            DV = {isa = PBXFileReference; path = Notes.xcdatamodel; sourceTree = "<group>"; };
            MOM = {isa = PBXFileReference; path = Legacy.momd; sourceTree = "<group>"; };
            MAP = {isa = PBXFileReference; path = Migration.mappingmodel; sourceTree = "<group>"; };
            L = {isa = XCConfigurationList; buildConfigurations = (C); };
            C = {isa = XCBuildConfiguration; name = Release; buildSettings = {SDKROOT = iphoneos; SWIFT_VERSION = 6.0; }; };
            T = {isa = PBXNativeTarget; name = CDApp; productType = "com.apple.product-type.application";
                 buildConfigurationList = L; buildPhases = (S, RES); };
            S = {isa = PBXSourcesBuildPhase; files = (BA, BP, BM, BD); };
            RES = {isa = PBXResourcesBuildPhase; files = (BMOM, BMAP); };
            BA = {isa = PBXBuildFile; fileRef = A; };
            BP = {isa = PBXBuildFile; fileRef = P; };
            BM = {isa = PBXBuildFile; fileRef = M; };
            BD = {isa = PBXBuildFile; fileRef = D; };
            BMOM = {isa = PBXBuildFile; fileRef = MOM; };
            BMAP = {isa = PBXBuildFile; fileRef = MAP; };
        }; rootObject = R; }''')
        write(repo, 'CDApp/CDApp.swift', 'import SwiftUI\n@main struct CDApp: App { var body: some Scene { WindowGroup { Text("CD") } } }\n')
        write(repo, 'CDApp/Persistence.swift', '''import CoreData

final class PersistenceController {
    let container: NSPersistentContainer
    init() {
        container = NSPersistentContainer(name: "Notes")
        container.loadPersistentStores { _, _ in }
    }
}
''')
        write(repo, 'CDApp/CustomPersistence.swift', '''import CoreData

func makeCustom() -> NSPersistentContainer {
    let container = NSPersistentContainer(name: "Notes")
    container.persistentStoreDescriptions = [NSPersistentStoreDescription()]
    return container
}
''')
        write(repo, 'CDApp/Notes.xcdatamodeld/Notes.xcdatamodel/contents', '<model/>')
        write(repo, 'CDApp/Legacy.momd/VersionInfo.plist', '<plist/>')
        write(repo, 'CDApp/Migration.mappingmodel/xcmapping.xml', '<mapping/>')
        git(repo, 'init', '-q')
        git(repo, 'add', '-A')
        git(repo, 'commit', '-q', '-m', 'coredata')
        status, _, err = self.run_main('migrate', str(repo), '--name', 'Ledger')
        self.assertEqual(status, 0, err)
        module = self.root / 'Modules/Ledger'
        self.assertTrue((module / 'Sources/LedgerFeature/Notes.xcdatamodeld/Notes.xcdatamodel/contents').is_file())
        self.assertTrue((module / 'Sources/LedgerFeature/Legacy.momd/VersionInfo.plist').is_file())
        self.assertTrue((module / 'Sources/LedgerFeature/Migration.mappingmodel/xcmapping.xml').is_file())
        package = (module / 'Package.swift').read_text(encoding='utf-8')
        self.assertIn('.process("Notes.xcdatamodeld"),', package)
        self.assertIn('.copy("Legacy.momd"),', package)
        self.assertIn('.copy("Migration.mappingmodel"),', package)
        helper_swift = (module / 'Sources/LedgerFeature/LedgerPersistentStore.swift').read_text(encoding='utf-8')
        self.assertIn('public enum LedgerPersistentStore', helper_swift)
        self.assertIn('Bundle.module.url(forResource: name, withExtension: "momd")', helper_swift)
        self.assertIn('NSPersistentStoreDescription(url: directory.appendingPathComponent("\\(name).sqlite"))', helper_swift)
        persistence = (module / 'Sources/LedgerFeature/Persistence.swift').read_text(encoding='utf-8')
        self.assertIn('LedgerPersistentStore.makeContainer(name: "Notes")', persistence)
        custom = (module / 'Sources/LedgerFeature/CustomPersistence.swift').read_text(encoding='utf-8')
        self.assertIn('NSPersistentContainer(name: "Notes")', custom)
        integration = (module / 'Integration/LedgerMiniApp.swift').read_text(encoding='utf-8')
        self.assertIn('LedgerPersistentStore.configure(storeDirectory: files.directoryURL)', integration)
        report = (module / 'MIGRATION.md').read_text(encoding='utf-8')
        self.assertIn('Custom Core Data container/description setups', report)
        self.assertIn('LedgerPersistentStore.resolvedStoreDirectory()', report)
        status, _, err = self.run_main('connect', 'Ledger')
        self.assertEqual(status, 0, err)

    def testWidgetKitExtensionSplitsIntoSeparateWidgetsProductAndSharedTarget(self):
        repo = Path(self.temporary.name) / 'widget_app'
        write(repo, 'WApp.xcodeproj/project.pbxproj', r'''{ objects = {
            R = {isa = PBXProject; buildConfigurationList = L; mainGroup = G; targets = (TAPP, TWIDGET, TKEY, ); };
            G = {isa = PBXGroup; children = (APPG, SHG, WG, KG, ); sourceTree = "<group>"; };
            APPG = {isa = PBXGroup; children = (FAPP, ); path = App; sourceTree = "<group>"; };
            SHG = {isa = PBXGroup; children = (FSHARED, ); path = Shared; sourceTree = "<group>"; };
            WG = {isa = PBXGroup; children = (FWBUNDLE, FWWIDGET, FWASSETS, ); path = Widgets; sourceTree = "<group>"; };
            KG = {isa = PBXGroup; children = (FK, ); path = Keys; sourceTree = "<group>"; };
            FAPP = {isa = PBXFileReference; path = WApp.swift; sourceTree = "<group>"; };
            FSHARED = {isa = PBXFileReference; path = ItemSnapshot.swift; sourceTree = "<group>"; };
            FWBUNDLE = {isa = PBXFileReference; path = WWidgetBundle.swift; sourceTree = "<group>"; };
            FWWIDGET = {isa = PBXFileReference; path = SummaryWidget.swift; sourceTree = "<group>"; };
            FWASSETS = {isa = PBXFileReference; path = WidgetAssets.xcassets; sourceTree = "<group>"; };
            FK = {isa = PBXFileReference; path = Keyboard.swift; sourceTree = "<group>"; };
            L = {isa = XCConfigurationList; buildConfigurations = (C); };
            C = {isa = XCBuildConfiguration; name = Release; buildSettings = {SDKROOT = iphoneos; SWIFT_VERSION = 6.0; }; };
            WL = {isa = XCConfigurationList; buildConfigurations = (WC); };
            WC = {isa = XCBuildConfiguration; name = Release; buildSettings = {SDKROOT = iphoneos; SWIFT_VERSION = 6.0; INFOPLIST_FILE = Widgets/Info.plist; }; };
            KL = {isa = XCConfigurationList; buildConfigurations = (KC); };
            KC = {isa = XCBuildConfiguration; name = Release; buildSettings = {SDKROOT = iphoneos; INFOPLIST_FILE = Keys/Info.plist; }; };
            TAPP = {isa = PBXNativeTarget; name = WApp; productType = "com.apple.product-type.application";
                    buildConfigurationList = L; buildPhases = (SAPP); };
            SAPP = {isa = PBXSourcesBuildPhase; files = (BFAPP, BFSHARED_A); };
            TWIDGET = {isa = PBXNativeTarget; name = WAppWidgets; productType = "com.apple.product-type.app-extension";
                       buildConfigurationList = WL; buildPhases = (SWIDGET, RWIDGET); };
            SWIDGET = {isa = PBXSourcesBuildPhase; files = (BFWBUNDLE, BFWWIDGET, BFSHARED_W); };
            RWIDGET = {isa = PBXResourcesBuildPhase; files = (BFWASSETS); };
            TKEY = {isa = PBXNativeTarget; name = WKeys; productType = "com.apple.product-type.app-extension";
                    buildConfigurationList = KL; buildPhases = (SKEY); };
            SKEY = {isa = PBXSourcesBuildPhase; files = (BFK); };
            BFAPP = {isa = PBXBuildFile; fileRef = FAPP; };
            BFSHARED_A = {isa = PBXBuildFile; fileRef = FSHARED; };
            BFSHARED_W = {isa = PBXBuildFile; fileRef = FSHARED; };
            BFWBUNDLE = {isa = PBXBuildFile; fileRef = FWBUNDLE; };
            BFWWIDGET = {isa = PBXBuildFile; fileRef = FWWIDGET; };
            BFWASSETS = {isa = PBXBuildFile; fileRef = FWASSETS; };
            BFK = {isa = PBXBuildFile; fileRef = FK; };
        }; rootObject = R; }''')
        write(repo, 'App/WApp.swift', 'import SwiftUI\n@main struct WApp: App { var body: some Scene { WindowGroup { Text(String(ItemSnapshot(count: 1).count)) } } }\n')
        write(repo, 'Shared/ItemSnapshot.swift', 'struct ItemSnapshot: Codable { let count: Int }\n')
        write(repo, 'Widgets/Info.plist', plistlib.dumps(
            {'NSExtension': {'NSExtensionPointIdentifier': 'com.apple.widgetkit-extension'}}))
        write(repo, 'Widgets/WWidgetBundle.swift', '''import SwiftUI
import WidgetKit

@main
struct WWidgetBundle: WidgetBundle {
    var body: some Widget {
        SummaryWidget()
        QuickControl()
    }
}
''')
        write(repo, 'Widgets/SummaryWidget.swift', '''import AppIntents
import SwiftUI
import WidgetKit

struct SelectSummaryIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Select Summary"
}

struct SummaryWidget: Widget {
    let kind = "com.example.summary"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: Provider()) { _ in
            let _ = UserDefaults(suiteName: "group.demo")
            Image("badge")
        }
    }
}

struct QuickControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.example.quick") {
            ControlWidgetButton(action: SelectSummaryIntent()) { Label("Go", systemImage: "bolt") }
        }
    }
}
''')
        write(repo, 'Widgets/WidgetAssets.xcassets/Contents.json', '{}')
        write(repo, 'Keys/Info.plist', plistlib.dumps(
            {'NSExtension': {'NSExtensionPointIdentifier': 'com.apple.keyboard-service'}}))
        write(repo, 'Keys/Keyboard.swift', 'struct Keyboard {}\n')
        git(repo, 'init', '-q')
        git(repo, 'add', '-A')
        git(repo, 'commit', '-q', '-m', 'widgets')
        status, _, err = self.run_main('migrate', str(repo), '--name', 'Pulse')
        self.assertEqual(status, 0, err)
        module = self.root / 'Modules/Pulse'
        # Shared model extracted without duplication, and referencing files get `import PulseShared`.
        self.assertTrue((module / 'Sources/PulseShared/ItemSnapshot.swift').is_file())
        self.assertFalse((module / 'Sources/PulseFeature/ItemSnapshot.swift').exists())
        self.assertFalse((module / 'Widgets/ItemSnapshot.swift').exists())
        self.assertIn('import PulseShared', (module / 'Sources/PulseFeature/WApp.swift').read_text(encoding='utf-8'))
        # Widget sources copied into Widgets/ with @main stripped and public visibility.
        bundle_swift = (module / 'Widgets/WWidgetBundle.swift').read_text(encoding='utf-8')
        self.assertNotIn('@main', bundle_swift)
        self.assertIn('public struct WWidgetBundle: WidgetBundle', bundle_swift)
        self.assertIn('public init() {}', bundle_swift)
        self.assertIn('public var body: some Widget', bundle_swift)
        widget_swift = (module / 'Widgets/SummaryWidget.swift').read_text(encoding='utf-8')
        self.assertIn('public struct SummaryWidget: Widget', widget_swift)
        self.assertIn('public struct QuickControl: ControlWidget', widget_swift)
        self.assertIn('Image("badge", bundle: .module)', widget_swift)
        self.assertTrue((module / 'Widgets/PulseWidgetsAppIntentsPackage.swift').is_file())
        self.assertTrue((module / 'WidgetIntegration/PulseWidgetAppIntentsPackage.swift').is_file())
        # Package.swift declares separate PulseWidgets product & target, plus PulseShared.
        package = (module / 'Package.swift').read_text(encoding='utf-8')
        self.assertIn('.library(name: "PulseFeature", targets: ["PulseFeature"]),', package)
        self.assertIn('.library(name: "PulseWidgets", targets: ["PulseWidgets"]),', package)
        self.assertIn('name: "PulseShared"', package)
        self.assertIn('name: "PulseWidgets"', package)
        self.assertIn('path: "Widgets"', package)
        self.assertIn('.process("WidgetAssets.xcassets"),', package)
        # JibunKitFeature.json wires widget product, sources, and widget expressions.
        manifest = json.loads((module / 'JibunKitFeature.json').read_text(encoding='utf-8'))
        self.assertEqual(manifest['widget'], {
            'products': ['PulseWidgets'],
            'sources': ['WidgetIntegration/**'],
            'widgets': ['SummaryWidget()', 'QuickControl()'],
        })
        # MIGRATION.md reports migration, App Group guidance, and omits WAppWidgets from "Not brought".
        report = (module / 'MIGRATION.md').read_text(encoding='utf-8')
        self.assertIn('Migrated WidgetKit extension target(s) (WAppWidgets)', report)
        self.assertIn('MiniAppStorage.sharedDefaults()', report)
        self.assertIn('Sources/PulseShared', report)
        not_brought = report.split('## Not brought from the app', 1)[1]
        self.assertIn('WKeys', not_brought)
        self.assertNotIn('WAppWidgets', not_brought)
        # Replace hardcoded App Group literal and verify connect + sync generate valid ModuleFeatures.swift.
        (module / 'Widgets/SummaryWidget.swift').write_text(
            widget_swift.replace('UserDefaults(suiteName: "group.demo")', 'try? MiniAppStorage.sharedDefaults()'),
            encoding='utf-8',
        )
        status, _, err = self.run_main('connect', 'Pulse')
        self.assertEqual(status, 0, err)
        helper = (self.root / MODULE.HELPER).read_text(encoding='utf-8')
        self.assertIn('widgetProducts: ["PulseWidgets"]', helper)
        self.assertIn('widgetSources: ["WidgetIntegration/**"]', helper)
        self.assertIn('widgets: ["SummaryWidget()", "QuickControl()"]', helper)

    def testAppIntentsAndAppShortcutsMigrationAndValidation(self):
        repo = Path(self.temporary.name) / 'intents_app'
        write(repo, 'IApp.xcodeproj/project.pbxproj', r'''{ objects = {
            R = {isa = PBXProject; buildConfigurationList = L; mainGroup = G; targets = (T); };
            G = {isa = PBXGroup; children = (F, ); sourceTree = "<group>"; };
            F = {isa = PBXFileSystemSynchronizedRootGroup; path = App; sourceTree = "<group>"; };
            L = {isa = XCConfigurationList; buildConfigurations = (C); };
            C = {isa = XCBuildConfiguration; name = Release; buildSettings = {SDKROOT = iphoneos; SWIFT_VERSION = 6.0; }; };
            T = {isa = PBXNativeTarget; name = IApp; productType = "com.apple.product-type.application";
                 buildConfigurationList = L; fileSystemSynchronizedGroups = (F, ); };
        }; rootObject = R; }''')
        write(repo, 'App/IApp.swift', 'import SwiftUI\n@main struct IApp: App { var body: some Scene { WindowGroup { Text("I") } } }\n')
        write(repo, 'App/Intents.swift', '''import AppIntents

struct AddTodoIntent: AppIntent {
    static var title: LocalizedStringResource = "Add Todo"
    @Parameter(title: "Text") var text: String
    func perform() async throws -> some IntentResult { .result() }
}

struct TodoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddTodoIntent(),
            phrases: ["Add a todo in \\(.applicationName)"],
            shortTitle: "Add Todo",
            systemImageName: "checkmark"
        )
    }
}
''')
        git(repo, 'init', '-q')
        git(repo, 'add', '-A')
        git(repo, 'commit', '-q', '-m', 'intents')
        status, _, err = self.run_main('migrate', str(repo), '--name', 'Todos')
        self.assertEqual(status, 0, err)
        module = self.root / 'Modules/Todos'
        pkg_swift = (module / 'Sources/TodosFeature/TodosAppIntentsPackage.swift').read_text(encoding='utf-8')
        self.assertIn('public struct TodosAppIntentsPackage: AppIntentsPackage', pkg_swift)
        self.assertIn('public init() {}', pkg_swift)
        integration = (module / 'Integration/TodosMiniApp.swift').read_text(encoding='utf-8')
        self.assertIn('struct TodosHostAppIntentsPackage: AppIntentsPackage', integration)
        self.assertIn('[TodosAppIntentsPackage.self]', integration)
        intents_swift = (module / 'Sources/TodosFeature/Intents.swift').read_text(encoding='utf-8')
        self.assertIn('public struct AddTodoIntent: AppIntent', intents_swift)
        self.assertIn('public static var title:', intents_swift)
        self.assertIn('public init() {}', intents_swift)
        self.assertIn('public func perform()', intents_swift)
        self.assertNotIn('struct TodoShortcuts: AppShortcutsProvider', intents_swift)
        fragment = (module / 'Integration/AppShortcuts.swift.fragment').read_text(encoding='utf-8')
        self.assertIn('AppShortcut(', fragment)
        self.assertIn('intent: AddTodoIntent()', fragment)
        manifest = json.loads((module / 'JibunKitFeature.json').read_text(encoding='utf-8'))
        self.assertEqual(manifest['appShortcuts'], {
            'source': 'Integration/AppShortcuts.swift.fragment',
            'imports': ['TodosFeature'],
        })
        status, _, err = self.run_main('connect', 'Todos')
        self.assertEqual(status, 0, err)
        helper = (self.root / MODULE.HELPER).read_text(encoding='utf-8')
        self.assertIn('FeatureAppShortcuts(owner: "todos", imports: ["TodosFeature"], '
                      'sourceFile: "Modules/Todos/Integration/AppShortcuts.swift.fragment")', helper)

        # Complex AppShortcutsProvider stays untouched and is documented in MIGRATION.md.
        complex_repo = Path(self.temporary.name) / 'complex_intents_app'
        write(complex_repo, 'CApp.xcodeproj/project.pbxproj',
              (repo / 'IApp.xcodeproj/project.pbxproj').read_text(encoding='utf-8').replace('IApp', 'CApp'))
        write(complex_repo, 'App/CApp.swift', 'import SwiftUI\n@main struct CApp: App { var body: some Scene { WindowGroup { Text("C") } } }\n')
        write(complex_repo, 'App/ComplexShortcuts.swift', '''import AppIntents

struct RunIntent: AppIntent {
    static var title: LocalizedStringResource = "Run"
    func perform() async throws -> some IntentResult { .result() }
}

struct ComplexShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        if Bool.random() {
            return [AppShortcut(intent: RunIntent(), phrases: ["Run \\(.applicationName)"],
                                shortTitle: "Run", systemImageName: "play")]
        }
        return []
    }
}
''')
        git(complex_repo, 'init', '-q')
        git(complex_repo, 'add', '-A')
        git(complex_repo, 'commit', '-q', '-m', 'complex')
        status, _, err = self.run_main('migrate', str(complex_repo), '--name', 'Runner')
        self.assertEqual(status, 0, err)
        runner = self.root / 'Modules/Runner'
        self.assertFalse((runner / 'Integration/AppShortcuts.swift.fragment').exists())
        runner_manifest = json.loads((runner / 'JibunKitFeature.json').read_text(encoding='utf-8'))
        self.assertNotIn('appShortcuts', runner_manifest)
        self.assertTrue((runner / 'Sources/RunnerFeature/RunnerAppIntentsPackage.swift').is_file())
        runner_report = (runner / 'MIGRATION.md').read_text(encoding='utf-8')
        self.assertIn('could not extract `AppShortcutsProvider` automatically', runner_report)
        self.assertIn('Integration/AppShortcuts.swift.fragment', runner_report)

    def testSingleWidgetAndArrayReturnShortcutsProviderEdgeCases(self):
        # Single @main Widget without a WidgetBundle, and inMemory: true SwiftData left untouched.
        widget_repo = Path(self.temporary.name) / 'single_widget'
        write(widget_repo, 'Single.xcodeproj/project.pbxproj', r'''{ objects = {
            R = {isa = PBXProject; buildConfigurationList = L; mainGroup = G; targets = (TAPP, TW); };
            G = {isa = PBXGroup; children = (AG, WG); sourceTree = "<group>"; };
            AG = {isa = PBXFileSystemSynchronizedRootGroup; path = App; sourceTree = "<group>"; };
            WG = {isa = PBXFileSystemSynchronizedRootGroup; path = Widget; sourceTree = "<group>"; };
            L = {isa = XCConfigurationList; buildConfigurations = (C); };
            C = {isa = XCBuildConfiguration; name = Release; buildSettings = {SDKROOT = iphoneos; SWIFT_VERSION = 6.0; }; };
            WL = {isa = XCConfigurationList; buildConfigurations = (WC); };
            WC = {isa = XCBuildConfiguration; name = Release; buildSettings = {SDKROOT = iphoneos; SWIFT_VERSION = 6.0; INFOPLIST_FILE = Widget/Info.plist; }; };
            TAPP = {isa = PBXNativeTarget; name = Single; productType = "com.apple.product-type.application";
                    buildConfigurationList = L; fileSystemSynchronizedGroups = (AG, ); };
            TW = {isa = PBXNativeTarget; name = SingleWidget; productType = "com.apple.product-type.app-extension";
                  buildConfigurationList = WL; fileSystemSynchronizedGroups = (WG, ); };
        }; rootObject = R; }''')
        write(widget_repo, 'App/SingleApp.swift', '''import SwiftUI
import SwiftData

@main
struct SingleApp: App {
    var body: some Scene {
        WindowGroup { Text("Hi") }
            .modelContainer(for: Item.self, inMemory: true)
    }
}
''')
        write(widget_repo, 'App/Shortcuts.swift', '''import AppIntents

struct FirstIntent: AppIntent {
    static var title: LocalizedStringResource = "First"
    func perform() async throws -> some IntentResult { .result() }
}

struct SecondIntent: AppIntent {
    static var title: LocalizedStringResource = "Second"
    func perform() async throws -> some IntentResult { .result() }
}

struct ArrayShortcuts: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor = .blue
    static var appShortcuts: [AppShortcut] {
        return [
            AppShortcut(intent: FirstIntent(), phrases: ["First \\(.applicationName)"],
                        shortTitle: "First", systemImageName: "1.circle"),
            AppShortcut(intent: SecondIntent(), phrases: ["Second \\(.applicationName)"],
                        shortTitle: "Second", systemImageName: "2.circle"),
        ]
    }
}
''')
        write(widget_repo, 'Widget/Info.plist', plistlib.dumps(
            {'NSExtension': {'NSExtensionPointIdentifier': 'com.apple.widgetkit-extension'}}))
        write(widget_repo, 'Widget/GlanceWidget.swift', '''import SwiftUI
import WidgetKit

@main
struct GlanceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.example.glance", provider: Provider()) { _ in Text("G") }
    }
}
''')
        git(widget_repo, 'init', '-q')
        git(widget_repo, 'add', '-A')
        git(widget_repo, 'commit', '-q', '-m', 'single')
        status, _, err = self.run_main('migrate', str(widget_repo), '--name', 'Glance')
        self.assertEqual(status, 0, err)
        module = self.root / 'Modules/Glance'
        # inMemory: true was NOT rewritten into a disk store.
        app_swift = (module / 'Sources/GlanceFeature/SingleApp.swift').read_text(encoding='utf-8')
        self.assertIn('.modelContainer(for: Item.self, inMemory: true)', app_swift)
        self.assertNotIn('storeDirectory:', app_swift)
        # Single @main Widget had @main stripped, made public, and wired into JibunKitFeature.json.
        w_swift = (module / 'Widgets/GlanceWidget.swift').read_text(encoding='utf-8')
        self.assertNotIn('@main', w_swift)
        self.assertIn('public struct GlanceWidget: Widget', w_swift)
        self.assertIn('public init() {}', w_swift)
        self.assertIn('public var body: some WidgetConfiguration', w_swift)
        manifest = json.loads((module / 'JibunKitFeature.json').read_text(encoding='utf-8'))
        self.assertEqual(manifest['widget'], {'products': ['GlanceWidgets'], 'widgets': ['GlanceWidget()']})
        # Array-return AppShortcutsProvider extracted both shortcuts and noted shortcutTileColor.
        fragment = (module / 'Integration/AppShortcuts.swift.fragment').read_text(encoding='utf-8')
        self.assertIn('intent: FirstIntent()', fragment)
        self.assertIn('intent: SecondIntent()', fragment)
        self.assertNotIn('return [', fragment)
        report = (module / 'MIGRATION.md').read_text(encoding='utf-8')
        self.assertIn('shortcutTileColor', report)
        status, _, err = self.run_main('connect', 'Glance')
        self.assertEqual(status, 0, err)


if __name__ == '__main__':
    unittest.main()
