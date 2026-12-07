import hashlib
import importlib.util
import json
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest
import zipfile

SCRIPTS = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('package_iphone_update', SCRIPTS / 'package_iphone_update.py')
package = importlib.util.module_from_spec(spec)
spec.loader.exec_module(package)


class IPhoneUpdatePackageTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.directory = Path(self.temporary.name)
        self.root = self.directory / 'repository'
        self.root.mkdir()
        self.git('init', '-q')
        self.sources = {
            name: f'fixture {name}'.encode()
            for name in (*package.FIXED_FILES, 'Sources/TolkPhone/TolkPhoneApp.swift',
                         'Sources/TolkPhone/Views/Settings.swift', 'Sources/TaktCore/Models.swift')
        }
        self.sources[package.CONFIG] = b'PRODUCT_BUNDLE_IDENTIFIER = local.takt.phone\nMARKETING_VERSION = 1.1\nCURRENT_PROJECT_VERSION = 2\n'
        for name, content in self.sources.items():
            self.write(name, content)
        self.write('.gitignore', b'Sources/TolkPhone/Ignored.swift\n')
        self.write('Sources/TolkPhone/Ignored.swift', b'ignored')
        self.write('Sources/TolkPhone/signing.p8', b'private placeholder')
        self.write('Sources/TolkPhone/user.sqlite', b'database placeholder')
        self.write('Sources/TolkPhone/xcuserdata/Private.swift', b'private Xcode workspace')
        self.write('TolkPhone.xcodeproj/xcuserdata/device.xcscheme', b'private Xcode workspace')

    def write(self, name, content):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)

    def git(self, *args):
        return subprocess.check_output(['git', *args], cwd=self.root, text=True).strip()

    def commit(self):
        self.git('add', '.')
        self.git('-c', 'user.name=Test', '-c', 'user.email=test@example.com', '-c', 'commit.gpgsign=false', 'commit', '-qm', 'Fixture')
        return self.git('rev-parse', 'HEAD')

    def verify_package(self, destination):
        self.assertEqual({path.name for path in destination.iterdir()}, {'TolkPhone.zip', 'manifest.json', 'install.py'})
        self.assertEqual((destination / 'install.py').read_bytes(), self.sources[package.INSTALLER])
        archive_path = destination / 'TolkPhone.zip'
        self.assertEqual(json.loads((destination / 'manifest.json').read_text()), {
            'schema': 1, 'bundle_id': 'local.takt.phone', 'version': '1.1', 'build': 2,
            'sha256': hashlib.sha256(archive_path.read_bytes()).hexdigest(),
        })
        with zipfile.ZipFile(archive_path) as archive:
            expected = self.sources.keys() - {package.INSTALLER}
            self.assertEqual(archive.namelist(), sorted(expected))
            for name in expected:
                self.assertEqual(archive.read(name), self.sources[name])
                self.assertTrue(stat.S_ISREG(archive.getinfo(name).external_attr >> 16))

    def test_local_payload_is_deterministic_and_excludes_private_files(self):
        first = self.directory / 'first'
        second = self.directory / 'second'
        package.package(self.root, first)
        (self.root / package.CONFIG).touch()
        package.package(self.root, second)
        self.verify_package(first)
        self.assertEqual((first / 'TolkPhone.zip').read_bytes(), (second / 'TolkPhone.zip').read_bytes())
        self.assertEqual((first / 'manifest.json').read_bytes(), (second / 'manifest.json').read_bytes())

    def test_release_payload_reads_pinned_commit_instead_of_local_files(self):
        self.write('.gitattributes', b'Sources/TaktCore/Models.swift export-ignore\n')
        commit = self.commit()
        self.write(package.CONFIG, self.sources[package.CONFIG].replace(b'VERSION = 2', b'VERSION = 3'))
        self.write(package.INSTALLER, b'new installer')
        self.write('Sources/TolkPhone/New.swift', b'new unpublished Swift source')
        destination = self.directory / 'release'
        package.package(self.root, destination, commit)
        self.verify_package(destination)

    def test_local_and_committed_symlinks_are_rejected(self):
        outside = self.directory / 'private.swift'
        outside.write_bytes(b'outside the workspace')
        (self.root / 'Sources/TolkPhone/Link.swift').symlink_to(outside)
        with self.assertRaisesRegex(ValueError, 'Link.swift'):
            package.package(self.root, self.directory / 'local')
        with self.assertRaisesRegex(ValueError, 'Link.swift'):
            package.package(self.root, self.directory / 'release', self.commit())

    def test_wrong_bundle_id_stops_before_creating_payload(self):
        self.write(package.CONFIG, self.sources[package.CONFIG].replace(b'local.takt.phone', b'other.app'))
        destination = self.directory / 'bad'
        with self.assertRaisesRegex(ValueError, 'TolkPhone.xcconfig'):
            package.package(self.root, destination)
        self.assertFalse(destination.exists())


if __name__ == '__main__':
    unittest.main()
