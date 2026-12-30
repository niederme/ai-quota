"""The App Store builds must never carry the Claude or OpenAI logo."""
import importlib.util
import json
from pathlib import Path
import plistlib
import re
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts'))
import service_logos

spec = importlib.util.spec_from_file_location('testflight', ROOT / 'scripts/testflight.py')
testflight = importlib.util.module_from_spec(spec)
spec.loader.exec_module(testflight)

STORE_MAC = {'AIQuotaStore', 'AIQuotaWidgetStore'}
DIRECT_MAC = {'AIQuota', 'AIQuotaWidget'}
IOS_WITH_ART = {'AIQuota-iOS', 'AIQuotaWidget-iOS'}


def fake_listing(command, text):
    """Stands in for assetutil: the fixture catalogs list their names as text."""
    names = Path(command[-1]).read_text().split()
    return '[' + ', '.join(f'{{"Name" : "{name}"}}' for name in names) + ']'


class SourceTests(unittest.TestCase):
    def sources(self, pattern):
        return [path for top in ('AIQuota', 'AIQuotaWidget', 'iOS', 'Packages', 'Branding')
                for path in (ROOT / top).rglob(pattern) if '.build' not in path.parts]

    def test_logo_artwork_lives_only_in_the_excluded_catalog(self):
        found = {path.name: path.parent.name for path in self.sources('logo-*.imageset')}
        self.assertEqual(found, {'logo-claude.imageset': 'ServiceLogos.xcassets', 'logo-openai.imageset': 'ServiceLogos.xcassets'})
        self.assertEqual(len(self.sources('logo-*.imageset')), 2)

    def test_views_never_name_an_artwork_file_directly(self):
        # The hosted iOS tests run in Debug, which always has the generic mark.
        named = {path.relative_to(ROOT).as_posix() for path in self.sources('*.swift')
                 if ROOT / 'iOS/Tests' not in path.parents
                 and re.search(r'"(logo-claude|logo-openai|service-mark)"', path.read_text())}
        self.assertEqual(named, {'Branding/ServiceMark.swift'})


class ProjectTests(unittest.TestCase):
    """Reads the generated Xcode project, which is what actually builds."""
    @classmethod
    def setUpClass(cls):
        if not Path('/usr/bin/plutil').exists():
            raise unittest.SkipTest('plutil is needed to read the Xcode project')
        cls.objects = testflight.project_objects()
        cls.targets = {obj['name']: obj for obj in cls.objects.values() if obj.get('isa') == 'PBXNativeTarget'}

    def settings(self, target):
        configs = self.objects[self.targets[target]['buildConfigurationList']]['buildConfigurations']
        return {self.objects[key]['name']: self.objects[key]['buildSettings'] for key in configs}

    def files(self, target):
        return {self.objects[self.objects[build]['fileRef']].get('path')
                for phase in self.targets[target]['buildPhases']
                for build in self.objects[phase].get('files', []) if 'fileRef' in self.objects[build]}

    def test_mac_store_targets_never_reference_the_logos(self):
        for target in STORE_MAC:
            self.assertFalse({name for name in self.files(target) if name and name.startswith('ServiceLogos')}, target)
            for name, settings in self.settings(target).items():
                self.assertNotIn('SERVICE_LOGOS', settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'], f'{target} {name}')

    def test_direct_mac_targets_always_have_the_logos(self):
        for target in DIRECT_MAC:
            self.assertIn('ServiceLogos.xcassets', self.files(target))
            for name, settings in self.settings(target).items():
                self.assertIn('SERVICE_LOGOS', settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'], f'{target} {name}')

    def test_ios_has_the_logos_only_in_the_personal_configuration(self):
        for target in IOS_WITH_ART:
            self.assertIn('ServiceLogos.xcassets', self.files(target))
            for name, settings in self.settings(target).items():
                condition = settings.get('SWIFT_ACTIVE_COMPILATION_CONDITIONS', '')
                if name == 'ReleasePersonal':
                    self.assertEqual(settings['EXCLUDED_SOURCE_FILE_NAMES'], '')
                    self.assertIn('SERVICE_LOGOS', condition)
                else:
                    self.assertEqual(settings['EXCLUDED_SOURCE_FILE_NAMES'], 'ServiceLogos.*', f'{target} {name}')
                    self.assertNotIn('SERVICE_LOGOS', condition, f'{target} {name}')

    def test_sign_in_code_action_is_named_for_each_build(self):
        for name, settings in self.settings('AIQuotaCopySignInCode-iOS').items():
            expected = 'Copy Codex sign-in code' if name == 'ReleasePersonal' else 'Copy sign-in code'
            self.assertEqual(settings['COPY_SIGN_IN_CODE_NAME'], expected, name)


class ArtifactTests(unittest.TestCase):
    def app(self, root, app, widget):
        path = Path(root) / 'AIQuota.app'
        for bundle, names in ((path, app), (path / 'PlugIns/Widget.appex', widget)):
            bundle.mkdir(parents=True, exist_ok=True)
            (bundle / 'Assets.car').write_text(names)
        return path, path / 'PlugIns/Widget.appex'

    def check(self, app, widget):
        with tempfile.TemporaryDirectory() as tmp, patch.object(service_logos.subprocess, 'check_output', fake_listing):
            bundles = self.app(tmp, app, widget)
            results = []
            for run in (lambda: service_logos.require_no_logos(bundles[0]), lambda: service_logos.require_logos(bundles)):
                try:
                    run()
                    results.append(True)
                except RuntimeError:
                    results.append(False)
            return tuple(results)

    def test_store_and_logo_builds_are_told_apart(self):
        both = 'service-mark logo-claude logo-openai'
        self.assertEqual(self.check('service-mark', 'service-mark'), (True, False))
        self.assertEqual(self.check(both, both), (False, True))
        # One stray logo is enough to stop a store build, and to fail a logo build.
        self.assertEqual(self.check('service-mark', 'service-mark logo-claude'), (False, False))
        self.assertEqual(self.check(both, 'service-mark'), (False, False))

    def test_store_build_rejects_a_loose_logo_file(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(service_logos.subprocess, 'check_output', fake_listing):
            app, _ = self.app(tmp, 'service-mark', 'service-mark')
            (app / 'art.txt').write_text('Logo-OpenAI.svg')
            with self.assertRaises(RuntimeError):
                service_logos.require_no_logos(app)


class UploadTests(unittest.TestCase):
    def test_archive_must_match_who_it_is_for(self):
        both = 'service-mark logo-claude logo-openai'
        for names, allowed in ((both, 'me'), ('service-mark', 'app-store')):
            with tempfile.TemporaryDirectory() as tmp, patch.object(service_logos.subprocess, 'check_output', fake_listing):
                app = Path(tmp) / 'Products/Applications/App.app'
                for path, suffix, art in ((app, '', names), (app / 'PlugIns/Widget.appex', '.mobilewidget', names),
                                          (app / 'PlugIns/Copy.appex', '.copySignInCode', None)):
                    path.mkdir(parents=True, exist_ok=True)
                    if art:
                        (path / 'Assets.car').write_text(art)
                    with (path / 'Info.plist').open('wb') as output:
                        plistlib.dump(dict(CFBundleIdentifier=testflight.BUNDLE + suffix, CFBundleVersion='173',
                                           CFBundleShortVersionString='2.1', DTPlatformName='iphoneos',
                                           DTPlatformVersion='.'.join(map(str, testflight.MIN_IOS_SDK))), output)
                state = dict(archive=tmp, build=173, version='2.1')
                for audience in testflight.AUDIENCES:
                    if audience == allowed:
                        testflight.verify_archive({**state, 'audience': audience})
                    else:
                        with self.assertRaises(RuntimeError):
                            testflight.verify_archive({**state, 'audience': audience})

    def test_only_the_logo_build_is_uploaded_as_internal_only(self):
        self.assertIs(testflight.export_options({'audience': 'me'})['testFlightInternalTestingOnly'], True)
        for state in ({'audience': 'app-store'}, {}):
            self.assertNotIn('testFlightInternalTestingOnly', testflight.export_options(state))
        plistlib.dumps(testflight.export_options({'audience': 'me'}))

    def finish(self, audience, attributes):
        """Runs `status --wait 0` on an uploaded build; returns the saved phase."""
        with tempfile.TemporaryDirectory() as tmp:
            run = Path(tmp)
            state = dict(worktree=str(testflight.ROOT), version='2.1', build=173, audience=audience, phase='uploaded')
            testflight.save(run, state)
            builds = [] if attributes is None else [{'id': 'b', 'attributes': {'version': '173', 'processingState': 'VALID', **attributes}}]
            beta = {'data': {'attributes': {'internalBuildState': 'IN_BETA_TESTING'}}}
            # testflight.py runs these checks while it holds the release lock, so don't take it again here.
            with patch.object(testflight.fcntl, 'flock'), \
                 patch.object(sys, 'argv', ['testflight.py', 'status', '--run', tmp, '--wait', '0']), \
                 patch.object(testflight, 'credentials', lambda: None), patch.object(testflight, 'XCODE', tmp), \
                 patch.object(testflight.ASC, 'builds', lambda api, version: builds), \
                 patch.object(testflight.ASC, 'get', lambda api, resource, **params: beta):
                try:
                    testflight.main()
                    failed = False
                except RuntimeError:
                    failed = True
            return failed, json.loads((run / 'state.json').read_text())['phase']

    def test_logo_upload_succeeds_only_once_apple_says_internal_only(self):
        self.assertEqual(self.finish('me', {'buildAudienceType': 'INTERNAL_ONLY'}), (False, 'available'))
        self.assertEqual(self.finish('me', {'buildAudienceType': 'APP_STORE_ELIGIBLE'}), (True, 'uploaded'))
        self.assertEqual(self.finish('me', {}), (True, 'uploaded'))    # Apple left the field out
        self.assertEqual(self.finish('me', None), (True, 'uploaded'))  # not listed yet
        self.assertEqual(self.finish('app-store', None), (False, 'uploaded'))
        self.assertEqual(self.finish('app-store', {'buildAudienceType': 'APP_STORE_ELIGIBLE'}), (False, 'available'))

    def test_release_asks_which_build(self):
        for arguments in (['release'], ['archive'], ['upload', '--for', 'me']):
            with patch.object(sys, 'argv', ['testflight.py', *arguments]), patch('sys.stderr'), self.assertRaises(SystemExit):
                testflight.main()


if __name__ == '__main__':
    unittest.main()
