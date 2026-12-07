import hashlib
import json
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import install_iphone_release as update


class PhoneInstallerTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.resources = Path(directory.name) / 'Толк.app/Contents/Resources/iPhoneUpdate'
        self.resources.mkdir(parents=True)
        self.state = Path(directory.name) / 'state.json'
        self.manifest = dict(schema=1, bundle_id=update.BUNDLE_ID, build=3, version='1.2', sha256='0' * 64)
        (self.resources / 'manifest.json').write_text(json.dumps(self.manifest))
        self.phone = {'identifier': 'paired-device', 'hardwareProperties': {'udid': 'paired-udid'}}

    def test_waits_for_the_pinned_phone(self):
        self.state.write_text(json.dumps({'udid': 'known-udid'}))
        with patch.object(update, 'connected_phones', return_value=[self.phone]), patch.object(update, 'app_on') as apps:
            self.assertIn('Ожидаем', update.update(self.resources, self.state))
        apps.assert_not_called()

    def test_never_downgrades_a_newer_iphone_app(self):
        with patch.object(update, 'connected_phones', return_value=[self.phone]), \
             patch.object(update, 'app_on', return_value={'bundleVersion': '4', 'version': '1.3'}), \
             patch.object(update, 'development_team') as team, patch.object(update, 'build_iphone') as build:
            self.assertIn('более новая', update.update(self.resources, self.state))
        team.assert_not_called()
        build.assert_not_called()

    def test_signed_build_is_installed_then_verified(self):
        old = {'bundleVersion': '2', 'version': '1.1'}
        new = {'bundleVersion': '3', 'version': '1.2'}
        expires = datetime.now(timezone.utc) + timedelta(days=7)
        app = self.resources / 'TolkPhone.app'
        with patch.object(update, 'connected_phones', return_value=[self.phone]), \
             patch.object(update, 'app_on', side_effect=[old, old, new]), \
             patch.object(update, 'development_team', return_value='ABCDEFGHIJ'), \
             patch.object(update, 'extract_payload'), patch.object(update, 'build_iphone', return_value=(app, expires)), \
             patch.object(update, 'run') as command:
            self.assertIn('1.2 установлен', update.update(self.resources, self.state))
        self.assertIn('codesign', command.call_args_list[0].args[0][0])
        self.assertIn('install', command.call_args_list[1].args[0])
        receipt = json.loads(self.state.read_bytes())
        self.assertEqual(receipt['build'], 3)
        self.assertEqual(receipt['udid'], 'paired-udid')
        self.assertEqual(receipt['expires'], expires.isoformat())

    def test_same_version_is_renewed_only_with_a_newer_profile(self):
        app = self.resources / 'TolkPhone.app'
        installed = {'bundleVersion': '3', 'version': '1.2'}
        expires = datetime.now(timezone.utc) + timedelta(hours=5)
        self.state.write_text(json.dumps(dict(build=3, expires=expires.isoformat(), udid='paired-udid', team='ABCDEFGHIJ')))
        with patch.object(update, 'connected_phones', return_value=[self.phone]), \
             patch.object(update, 'app_on', return_value=installed), patch.object(update, 'extract_payload'), \
             patch.object(update, 'build_iphone', return_value=(app, expires)), patch.object(update, 'run') as command:
            self.assertIn('пока не выдал', update.update(self.resources, self.state))
        self.assertEqual(command.call_count, 1)  # Seal verification, no installation.

    def test_archive_rejects_bad_hash_and_paths(self):
        destination = self.resources / 'extract'
        archive = self.resources / 'TolkPhone.zip'
        with ZipFile(archive, 'w') as package:
            for name in sorted(update.PROJECT_FILES):
                package.writestr(name, 'fixture')
            package.writestr('Sources/TolkPhone/../../../escape', 'invalid')
        with self.assertRaisesRegex(update.UpdateError, 'не совпадает'):
            update.extract_payload(self.resources, self.manifest, destination)
        self.manifest['sha256'] = hashlib.sha256(archive.read_bytes()).hexdigest()
        with self.assertRaisesRegex(update.UpdateError, 'неподдерживаемый путь'):
            update.extract_payload(self.resources, self.manifest, destination)
        self.assertFalse((destination.parent / 'escape').exists())


if __name__ == '__main__':
    unittest.main()
