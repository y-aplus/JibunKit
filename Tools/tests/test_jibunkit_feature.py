import contextlib
import importlib.util
import io
import json
from pathlib import Path
import re
import shutil
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location('jibunkit_feature', ROOT / 'Tools/jibunkit-feature.py')
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class JibunKitFeatureTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        shutil.copytree(ROOT / 'Tuist/Templates', self.root / 'Tuist/Templates')

    def tearDown(self):
        self.temporary.cleanup()

    def manifest(self, name='Notes'):
        return self.root / 'Modules' / name / 'JibunKitFeature.json'

    def write_manifest(self, data, name='Notes'):
        self.manifest(name).write_text(json.dumps(data), encoding='utf-8')

    def helper(self):
        return (self.root / MODULE.HELPER).read_text(encoding='utf-8')

    def testNewCreatesEveryTemplateFileAndConnectsTheFeature(self):
        MODULE.new(self.root, 'Notes')
        template = (ROOT / 'Tuist/Templates/feature/feature.swift').read_text(encoding='utf-8')
        expected = {path.replace('\\(name)', 'Notes') for path in re.findall(r'\.file\(path: "([^"]+)"', template)}
        created = {path.relative_to(self.root).as_posix() for path in (self.root / 'Modules').rglob('*') if path.is_file()}
        self.assertEqual(created, expected)
        integration = (self.root / 'Modules/Notes/Integration/NotesMiniApp.swift').read_text(encoding='utf-8')
        self.assertIn('MiniAppID("notes")', integration)
        self.assertNotIn('{{', integration)
        helper = self.helper()
        self.assertIn('id: "notes"', helper)
        self.assertIn('path: "Modules/Notes"', helper)
        self.assertIn('definitions: ["NotesMiniApp.definition"]', helper)
        self.assertFalse(MODULE.sync(self.root, check=True))

    def testNewCommandCreatesTheFeature(self):
        # main() once assigned a local named new, which hid the new() function.
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            status = MODULE.main(['--root', str(self.root), 'new', '--name', 'Notes'])
        self.assertEqual(status, 0, err.getvalue())
        self.assertIn('Created Modules/Notes', out.getvalue())
        self.assertTrue(self.manifest().is_file())

    def testNewRefusesInvalidNamesAndExistingDirectories(self):
        for name in ['notes', 'Notes-App', '9Notes', '']:
            with self.assertRaises(MODULE.FeatureError):
                MODULE.new(self.root, name)
        MODULE.new(self.root, 'Notes')
        with self.assertRaises(MODULE.FeatureError):
            MODULE.new(self.root, 'Notes')

    def testCommittedHelperMatchesTheRepository(self):
        # A derived host that added module Features compares against its own.
        self.assertEqual(MODULE.render(MODULE.modules(ROOT)), (ROOT / MODULE.HELPER).read_text(encoding='utf-8'))
        self.assertIn('public static let all: [ModuleFeature] = [\n    ]\n', MODULE.render([]))

    def testCheckFailsUntilSyncRuns(self):
        MODULE.new(self.root, 'Notes', run_sync=False)
        with self.assertRaises(MODULE.FeatureError):
            MODULE.sync(self.root, check=True)
        self.assertTrue(MODULE.sync(self.root))
        self.assertFalse(MODULE.sync(self.root, check=True))

    def testFeaturesAreOrderedByDirectoryAndIDsMustBeUnique(self):
        MODULE.new(self.root, 'Zeta')
        MODULE.new(self.root, 'Alpha')
        helper = self.helper()
        self.assertLess(helper.index('Modules/Alpha'), helper.index('Modules/Zeta'))
        data = json.loads(self.manifest('Zeta').read_text(encoding='utf-8'))
        data['id'] = 'alpha'
        self.write_manifest(data, 'Zeta')
        with self.assertRaisesRegex(MODULE.FeatureError, "'alpha' is used by both Modules/Alpha and Modules/Zeta"):
            MODULE.sync(self.root)

    def testTwoFeaturesNamingTheSameFileOrTypeStopSync(self):
        MODULE.new(self.root, 'Alpha')
        MODULE.new(self.root, 'Beta')
        shared = 'enum Shared {}\n'
        (self.root / 'Modules/Alpha/Integration/Helpers.swift').write_text(shared, encoding='utf-8')
        (self.root / 'Modules/Beta/Integration/Helpers.swift').write_text('struct Other {}\n', encoding='utf-8')
        with self.assertRaisesRegex(MODULE.FeatureError, r'two files named Helpers\.swift: '
                                    r'Modules/Alpha/Integration/Helpers\.swift \(alpha\), '
                                    r'Modules/Beta/Integration/Helpers\.swift \(beta\)'):
            MODULE.sync(self.root)
        (self.root / 'Modules/Beta/Integration/Helpers.swift').rename(self.root / 'Modules/Beta/Integration/BetaHelpers.swift')
        (self.root / 'Modules/Beta/Integration/BetaHelpers.swift').write_text(
            '#if os(iOS)\n@MainActor public enum Shared {\n    struct Nested {}\n}\n#endif\n', encoding='utf-8')
        with self.assertRaisesRegex(MODULE.FeatureError, r'Shared is declared at file scope by more than one owner '
                                    r'in the app target: Modules/Alpha/Integration/Helpers\.swift:1 \(alpha\), '
                                    r'Modules/Beta/Integration/BetaHelpers\.swift:2 \(beta\)'):
            MODULE.sync(self.root)
        # Private names, nested types and extensions stay inside their file or type.
        (self.root / 'Modules/Beta/Integration/BetaHelpers.swift').write_text(
            'private enum Shared {}\nextension Shared {}\nenum Beta {\n    enum Shared {}\n}\n', encoding='utf-8')
        self.assertFalse(MODULE.sync(self.root, check=True))

    def testFeatureSourcesMustNotCollideWithTheHostOrItsGeneratedFiles(self):
        MODULE.new(self.root, 'Notes')
        host = self.root / 'Sources/JibunKit'
        host.mkdir(parents=True)
        (host / 'JibunKitApp.swift').write_text('@main\nstruct JibunKitApp {}\nlet sharedValue = 1\n', encoding='utf-8')
        integration = self.root / 'Modules/Notes/Integration'
        (integration / 'Values.swift').write_text('var sharedValue = 2\n', encoding='utf-8')
        with self.assertRaisesRegex(MODULE.FeatureError, r'sharedValue .*JibunKitApp\.swift:3 \(host\), .*Values\.swift:1 \(notes\)'):
            MODULE.sync(self.root)
        (integration / 'Values.swift').unlink()
        (integration / 'ModuleFeatureRegistry.swift').write_text('enum NotesRegistry {}\n', encoding='utf-8')
        with self.assertRaisesRegex(MODULE.FeatureError, r'GeneratedFeatureSources/ModuleFeatureRegistry\.swift \(generated\)'):
            MODULE.sync(self.root)

    def testHostTargetSourcesMatchProjectSwift(self):
        project = (ROOT / 'Project.swift').read_text(encoding='utf-8')
        self.assertIn('globs: ["Sources/JibunKit/**", "GeneratedFeatureSources/**"] + ModuleFeatures.appSources', project)
        self.assertIn('globs: ["Sources/JibunKitWidget/**", "GeneratedWidgetSources/**"] + ModuleFeatures.widgetSources', project)
        for _, generated in MODULE.HOST_TARGET_SOURCES.values():
            for path in generated:
                self.assertIn(f'"{path}"', project)

    def testRejectsMistakesBeforeTuistRuns(self):
        MODULE.new(self.root, 'Notes')
        base = json.loads(self.manifest().read_text(encoding='utf-8'))
        cases = {
            'unknown keys': {**base, 'definition': ['NotesMiniApp.definition']},
            'schema': {**base, 'schema': 2},
            'lowercase letter': {**base, 'id': 'Notes'},
            'does not declare': {**base, 'products': ['NoteFeature']},
            'inside the Feature': {**base, 'sources': ['../Other/**']},
            'missing directory': {**base, 'sources': ['Integrations/**']},
            'at least one definition': {**base, 'definitions': []},
            'unsupported value': {**base, 'definitions': ['NotesMiniApp.definition; exit(1)']},
            'host identity': {**base, 'app': {'infoPlist': {'CFBundleIdentifier': 'x'}}},
            'must not be null': {**base, 'app': {'infoPlist': {'NSCameraUsageDescription': None}}},
            'string tables': {**base, 'app': {'localizedInfoPlist': {'ja': {'NSCameraUsageDescription': 1}}}},
            'one file': {**base, 'appShortcuts': {'source': 'Integration'}},
        }
        for message, data in cases.items():
            with self.subTest(message):
                self.write_manifest(data)
                with self.assertRaisesRegex(MODULE.FeatureError, message):
                    MODULE.sync(self.root)

    def testRendersBuildRequirementsWidgetsAndShortcutsAsSwiftLiterals(self):
        MODULE.new(self.root, 'Notes')
        widget_dir = self.root / 'Modules/Notes/Widget'
        widget_dir.mkdir()
        (self.root / 'Modules/Notes/Integration/AppShortcuts.swift.fragment').write_text('// shortcuts\n', encoding='utf-8')
        package = self.root / 'Modules/Notes/Package.swift'
        package.write_text(package.read_text(encoding='utf-8').replace(
            'products: [', 'products: [.library(name: "NotesWidgetKit", targets: ["NotesFeature"]), '), encoding='utf-8')
        data = json.loads(self.manifest().read_text(encoding='utf-8'))
        data['app'] = {
            'infoPlist': {'NSCameraUsageDescription': 'Scan "codes"\\n', 'UIBackgroundModes': ['audio'],
                          'Flag': True, 'Count': 2, 'Empty': {}},
            'localizedInfoPlist': {'ja': {'NSCameraUsageDescription': 'コードを読み取ります'}},
        }
        data['widget'] = {'products': ['NotesWidgetKit'], 'sources': ['Widget/**'], 'widgets': ['NotesWidget()']}
        data['appShortcuts'] = {'source': 'Integration/AppShortcuts.swift.fragment', 'imports': ['AppIntents']}
        self.write_manifest(data)
        MODULE.sync(self.root)
        helper = self.helper()
        self.assertIn('"NSCameraUsageDescription": "Scan \\"codes\\"\\\\n"', helper)
        self.assertIn('"UIBackgroundModes": ["audio"]', helper)
        self.assertIn('"Flag": true, "Count": 2, "Empty": [:]', helper)
        self.assertIn('localizedInfoPlist: ["ja": ["NSCameraUsageDescription": "コードを読み取ります"]]', helper)
        self.assertIn('widgetProducts: ["NotesWidgetKit"]', helper)
        self.assertIn('widgetSources: ["Widget/**"]', helper)
        self.assertIn('widgets: ["NotesWidget()"]', helper)
        self.assertIn('sourceFile: "Modules/Notes/Integration/AppShortcuts.swift.fragment"', helper)
        self.assertNotIn('widget: FeatureBuildRequirement', helper)

    def testCheckReportsStandaloneAppCodeAndHonoursAllowMarkers(self):
        sources = self.root / 'Modules/Notes/Sources/NotesFeature'
        sources.mkdir(parents=True)
        (sources / 'Notes.swift').write_text('\n'.join([
            '@main',
            'let a = UserDefaults.standard',
            'let b = UserDefaults.standard // jibunkit: allow standard-defaults',
            '// UIApplication.shared.open(url)',
            'UIApplication.shared.open(url)',
            '@AppStorage("x") var x = 1',
            '@AppStorage("y", store: shared) var y = 1',
            'Tips.configure()',
            'NavigationStack { // jibunkit: allow navigation-stack, color-scheme',
            'try await UNUserNotificationCenter.current().setBadgeCount(1)',
            'try await context.setBadgeCount(1)',
        ]), encoding='utf-8')
        example = self.root / 'Modules/Notes/Example'
        example.mkdir(parents=True)
        (example / 'App.swift').write_text('@main\nstruct App {}\n', encoding='utf-8')
        found = [(path.name, line, rule) for path, line, rule, _, _ in MODULE.check([self.root / 'Modules/Notes'])]
        self.assertEqual(found, [
            ('Notes.swift', 1, 'app-entry'),
            ('Notes.swift', 2, 'standard-defaults'),
            ('Notes.swift', 5, 'open-url'),
            ('Notes.swift', 6, 'standard-defaults'),
            ('Notes.swift', 8, 'tips-configure'),
            ('Notes.swift', 10, 'badge'),
        ])

    def testCheckRulesLinkToExistingDocuments(self):
        for rule, _, _, doc in MODULE.CHECKS:
            with self.subTest(rule):
                path, _, anchor = doc.partition('#')
                document = ROOT / path
                self.assertTrue(document.is_file(), doc)
                if anchor:
                    headings = re.findall(r'^#+ (.+)$', document.read_text(encoding='utf-8'), re.MULTILINE)
                    slugs = {re.sub(r'[^\w\- ]', '', heading.lower()).replace(' ', '-') for heading in headings}
                    self.assertIn(anchor, slugs, doc)

    def testSwiftStringEscapesControlCharacters(self):
        self.assertEqual(MODULE.swift_string('a\\b"c\n\t\x01'), '"a\\\\b\\"c\\n\\t\\u{1}"')

    def testHostVersionConstantsMatchWorkflowExpectations(self):
        project = (ROOT / 'Project.swift').read_text(encoding='utf-8')
        short_matches = re.findall(r'^let appShortVersion:\s*Plist\.Value\s*=\s*"([^"]+)"\s*$', project, re.MULTILINE)
        build_matches = re.findall(r'^let appBuildVersion:\s*Plist\.Value\s*=\s*"([^"]+)"\s*$', project, re.MULTILINE)
        self.assertEqual(len(short_matches), 1)
        self.assertEqual(len(build_matches), 1)
        self.assertEqual(project.count('"CFBundleShortVersionString": appShortVersion'), 6)
        self.assertEqual(project.count('"CFBundleVersion": appBuildVersion'), 6)
        self.assertIsNone(re.search(r'"CFBundle(?:ShortVersionString|Version)":\s*"', project))

        workflow = (ROOT / '.github/workflows/build-ios.yml').read_text(encoding='utf-8')
        wf_short = re.findall(r'^\s*EXPECTED_SHORT_VERSION:\s*"([^"]+)"\s*$', workflow, re.MULTILINE)
        wf_build = re.findall(r'^\s*EXPECTED_BUILD_VERSION:\s*"([^"]+)"\s*$', workflow, re.MULTILINE)
        self.assertEqual(wf_short, short_matches)
        self.assertEqual(wf_build, build_matches)
        self.assertIsNone(re.search(r'Print :CFBundle(?:ShortVersionString|Version).*=\s*[0-9]', workflow))
        self.assertIsNone(re.search(r'verify-p1-device-ipa\.py.*--(?:version|build)\s+[0-9]', workflow))

    def testStarterTemplatesScaffoldAndPassCheck(self):
        for template, name, marker in [
            ('swiftdata', 'Journal', 'MiniAppFiles.shared(context: context)'),
            ('api', 'FeedReader', 'URLSession(configuration: .ephemeral)'),
        ]:
            with self.subTest(template=template):
                module = MODULE.new(self.root, name, run_sync=True, template=template)
                findings = MODULE.check([module])
                self.assertEqual(findings, [])
                integration = (module / 'Integration' / f'{name}MiniApp.swift').read_text(encoding='utf-8')
                view = (module / 'Sources' / f'{name}Feature' / f'{name}RootView.swift').read_text(encoding='utf-8')
                self.assertTrue(marker in integration or marker in view)


if __name__ == '__main__':
    unittest.main()
